# OpenProject seed for the "ticket -> Coder Agents -> pull request" demo (OpenProject 18.0.x).
# Idempotent: safe to run on every start.
#
# Invoked by scripts/Start-Demo.ps1:
#   docker compose exec -T -e ... openproject bash -lc 'cd /app && bundle exec rails runner /seed/seed.rb'
#
# Environment variables (all set by Start-Demo.ps1 from demo.config.json):
#   OP_PROJECT_IDENTIFIER, OP_PROJECT_NAME, OP_PROJECT_DESCRIPTION
#   OP_AGENT_LOGIN, OP_AGENT_FIRSTNAME, OP_AGENT_LASTNAME, OP_AGENT_EMAIL, OP_AGENT_PASSWORD
#   OP_REVIEW_STATUS     name of the status the agent sets after opening the PR
#   OP_TICKETS_FILE      JSON file with the demo tickets (array of {type, subject, description})
#   OP_LANGUAGE          UI language of admin and agent user
#   OP_CREATE_TOKEN      "1" = create a new API token for the agent user and print it

require "json"

def say(msg) = puts("[seed] #{msg}")

def env!(key)
  value = ENV[key].to_s
  raise "Environment variable #{key} is not set" if value.empty?

  value
end

def ok!(result, what)
  return result.result if result.success?

  raise "#{what} failed: #{result.errors.full_messages.join(', ')}"
end

language = ENV.fetch("OP_LANGUAGE", "en")
admin = User.find_by!(login: "admin")
User.current = admin
admin.update!(language:) if admin.language != language

# 1) Agent user - the agent comments on tickets under this name
agent_login = env!("OP_AGENT_LOGIN")
bot = User.find_by(login: agent_login)
unless bot
  bot = User.new(
    login: agent_login,
    firstname: env!("OP_AGENT_FIRSTNAME"),
    lastname: env!("OP_AGENT_LASTNAME"),
    mail: env!("OP_AGENT_EMAIL"),
    language:,
    admin: false
  )
  bot.password = env!("OP_AGENT_PASSWORD")
  bot.password_confirmation = bot.password
  bot.status = User.statuses[:active]
  bot.save!
  say "User created: #{bot.name} (ID #{bot.id})"
end

# 2) Review status + workflow transitions for all relevant roles/types
review_name = env!("OP_REVIEW_STATUS")
review = Status.find_by(name: review_name)
unless review
  review = Status.new(name: review_name)
  review.category = "in_progress" if review.respond_to?(:category=)
  review.is_closed = false if review.respond_to?(:is_closed=)
  review.save!
  say "Status '#{review_name}' created"
end

status_names = ["New", "In progress", review_name, "Closed", "On hold", "Rejected"].uniq
statuses = Status.where(name: status_names).to_a
roles = Role.where(name: ["Project admin", "Member"]).to_a
tickets = JSON.parse(File.read(env!("OP_TICKETS_FILE")))
type_names = (["Task", "Bug", "Feature"] + tickets.map { |t| t.fetch("type") }).uniq
types = Type.where(name: type_names).to_a
missing_types = type_names - types.map(&:name)
raise "Unknown work package type(s): #{missing_types.join(', ')}" if missing_types.any?

types.each do |type|
  roles.each do |role|
    statuses.each do |from|
      statuses.each do |to|
        next if from == to

        if defined?(Workflows::StatusTransition) && type.respond_to?(:default_variant)
          Workflows::StatusTransition.find_or_create_by!(workflow: type.default_variant.workflow, role:, old_status: from, new_status: to)
        elsif type.respond_to?(:default_variant)
          Workflow.find_or_create_by!(type_variant: type.default_variant, role:, old_status: from, new_status: to)
        else
          Workflow.find_or_create_by!(type:, role:, old_status: from, new_status: to)
        end
      end
    end
  end
end
say "Workflows updated for #{types.map(&:name).join(', ')}"

# 3) Project + members
identifier = env!("OP_PROJECT_IDENTIFIER")
project = Project.find_by(identifier:)
unless project
  attrs = {
    name: env!("OP_PROJECT_NAME"),
    identifier:,
    public: false,
    description: ENV.fetch("OP_PROJECT_DESCRIPTION", "")
  }
  # OpenProject 18+ distinguishes project / program / portfolio
  attrs[:workspace_type] = "project" if Project.defined_enums.key?("workspace_type")
  project = ok!(Projects::CreateService.new(user: admin).call(**attrs), "Create project")
  say "Project created: #{project.name}"
end

if defined?(ProjectType) && ProjectType.column_names.include?("variant_id")
  # OpenProject 18+: types are attached to the project via ProjectType (with type variant)
  enabled_ids = ProjectType.where(project_id: project.id).pluck(:type_id)
  types.reject { |t| enabled_ids.include?(t.id) }.each do |t|
    ProjectType.create!(project_id: project.id, type_id: t.id, variant_id: t.default_variant.id)
  end
else
  project.types << (types - project.types) if (types - project.types).any?
end
unless project.module_enabled?("work_package_tracking")
  project.enabled_module_names = project.enabled_module_names + ["work_package_tracking"]
  project.save!
end
project.reload

project_admin = Role.find_by!(name: "Project admin")
[admin, bot].each do |principal|
  next if Member.exists?(project:, principal:)

  ok!(Members::CreateService.new(user: admin).call(project:, principal:, roles: [project_admin]), "Add member #{principal.login}")
  say "Member added: #{principal.name}"
end

# 4) Demo tickets (from OP_TICKETS_FILE)
tickets.each do |t|
  subject = t.fetch("subject")
  next if WorkPackage.exists?(project:, subject:)

  wp = ok!(WorkPackages::CreateService.new(user: admin).call(
    project:,
    type: Type.find_by!(name: t.fetch("type")),
    subject:,
    description: t.fetch("description", "")
  ), "Ticket '#{subject}'")
  say "Ticket OP##{wp.id} created: #{wp.subject}"
end

# 5) API token for the agent user (the plain value is only available on creation)
if ENV["OP_CREATE_TOKEN"] == "1"
  Token::API.where(user: bot).destroy_all
  token = Token::API.create!(user: bot, token_name: "coder-agents-demo")
  puts "OP_AGENT_TOKEN=#{token.plain_value}"
end

puts "OP_AGENT_USER_ID=#{bot.id}"
puts "OP_PROJECT_ID=#{project.id}"
first = WorkPackage.where(project:).order(:id).first
puts "OP_FIRST_TICKET_ID=#{first&.id}"
say "Done."
