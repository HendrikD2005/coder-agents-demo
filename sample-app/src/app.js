import { TodoStore } from './store.js';

const MAX_BODY_BYTES = 64 * 1024;

function sendJson(res, status, body) {
  const payload = body === undefined ? '' : JSON.stringify(body);
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(payload);
}

function sendError(res, status, message) {
  sendJson(res, status, { error: message });
}

async function readJson(req) {
  let size = 0;
  const chunks = [];
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_BODY_BYTES) throw new HttpError(413, 'Request body too large');
    chunks.push(chunk);
  }
  if (chunks.length === 0) return {};
  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } catch {
    throw new HttpError(400, 'Request body must be valid JSON');
  }
}

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function parseId(value) {
  const id = Number.parseInt(value, 10);
  if (!Number.isInteger(id) || id < 1 || String(id) !== value) {
    throw new HttpError(400, 'Todo id must be a positive integer');
  }
  return id;
}

/**
 * Creates the request handler of the todo API.
 *
 * Routes:
 *   GET    /api/todos        list all todos
 *   POST   /api/todos        create a todo   {"title": "..."}
 *   GET    /api/todos/:id    get one todo
 *   PATCH  /api/todos/:id    update a todo   {"title"?: "...", "done"?: true}
 *   DELETE /api/todos/:id    delete a todo
 */
export function createApp({ store = new TodoStore() } = {}) {
  return async function handle(req, res) {
    try {
      const url = new URL(req.url, 'http://localhost');
      const parts = url.pathname.split('/').filter(Boolean);

      if (parts[0] !== 'api' || parts[1] !== 'todos' || parts.length > 3) {
        return sendError(res, 404, 'Not found');
      }

      if (parts.length === 2) {
        if (req.method === 'GET') return sendJson(res, 200, store.list());
        if (req.method === 'POST') {
          const body = await readJson(req);
          const title = typeof body.title === 'string' ? body.title : '';
          return sendJson(res, 201, store.create(title));
        }
        return sendError(res, 405, 'Method not allowed');
      }

      const id = parseId(parts[2]);
      if (req.method === 'GET') {
        const todo = store.get(id);
        return todo ? sendJson(res, 200, todo) : sendError(res, 404, 'Todo not found');
      }
      if (req.method === 'PATCH') {
        const body = await readJson(req);
        if (body.done !== undefined && typeof body.done !== 'boolean') {
          return sendError(res, 400, '"done" must be a boolean');
        }
        const todo = store.update(id, body);
        return todo ? sendJson(res, 200, todo) : sendError(res, 404, 'Todo not found');
      }
      if (req.method === 'DELETE') {
        return store.delete(id) ? sendJson(res, 204) : sendError(res, 404, 'Todo not found');
      }
      return sendError(res, 405, 'Method not allowed');
    } catch (err) {
      if (err instanceof HttpError) return sendError(res, err.status, err.message);
      console.error(err);
      return sendError(res, 500, 'Internal server error');
    }
  };
}
