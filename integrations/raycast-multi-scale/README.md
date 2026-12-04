# multi-scale for Raycast

Drive [multi-scale](https://github.com/laststance/multi-scale) from Raycast:

- Set App Zoom
- Zoom App In
- Zoom App Out
- Reset App Zoom

Each command wraps the `multi-scale` CLI. Leave the app argument blank to use the frontmost app; otherwise use an app name, bundle id, or `pid:<number>`.

## Development

```
pnpm install
pnpm run typecheck
pnpm run build
pnpm run dev
```

`pnpm run dev` loads the extension into Raycast.
