# Conventions for agents

- Runtime: Node.js 22, ES modules, no third-party dependencies. Do not add packages.
- Code lives in `src/`, tests in `test/` (built-in `node:test` runner and `node:assert/strict`).
- Run `npm test` before every commit; all tests must pass.
- Every behavior change needs a test. Keep handlers small and return JSON errors as `{"error": "..."}`.
- Keep `README.md` in sync when you add or change an endpoint.
