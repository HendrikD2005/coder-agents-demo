import { createServer } from 'node:http';
import { createApp } from './app.js';

const port = Number.parseInt(process.env.PORT ?? '3000', 10);

createServer(createApp()).listen(port, () => {
  console.log(`todo-api listening on http://localhost:${port}`);
});
