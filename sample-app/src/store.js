// In-memory todo store. Data is lost when the process stops.
export class TodoStore {
  #todos = new Map();
  #nextId = 1;

  list() {
    return [...this.#todos.values()];
  }

  get(id) {
    return this.#todos.get(id);
  }

  create(title) {
    const todo = { id: this.#nextId++, title, done: false, createdAt: new Date().toISOString() };
    this.#todos.set(todo.id, todo);
    return todo;
  }

  update(id, changes) {
    const todo = this.#todos.get(id);
    if (!todo) return undefined;
    if (changes.title !== undefined) todo.title = changes.title;
    if (changes.done !== undefined) todo.done = changes.done;
    return todo;
  }

  delete(id) {
    return this.#todos.delete(id);
  }
}
