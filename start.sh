#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
PORT="${PORT:-3000}"
DIST_DIR="$PROJECT_DIR/dist"
DEPLOYMENT_FILE="/home/runner/work/_temp/omgithub-web/deployment-output.json"

/usr/bin/time -p mkdir -p "$DIST_DIR" "$(dirname "$DEPLOYMENT_FILE")"
/usr/bin/time -p node -e 'const fs=require("node:fs"); fs.writeFileSync(process.argv[1], JSON.stringify({project:process.argv[2],directory:process.argv[3]}))' "$DEPLOYMENT_FILE" "$PROJECT_DIR" "$DIST_DIR"

# Install/build supported package projects. A prebuilt dist directory is retained
# when it already contains an index.html and there is no package build to run.
if [[ -f package.json ]]; then
  /usr/bin/time -p node -e 'const p=require("./package.json"); if(!p || typeof p!=="object") process.exit(1)'
  if [[ -f package-lock.json ]]; then
    /usr/bin/time -p npm ci --no-audit --no-fund
  else
    /usr/bin/time -p npm install --no-audit --no-fund
  fi
  if /usr/bin/time -p node -e 'process.exit(require("./package.json").scripts?.build ? 0 : 1)'; then
    /usr/bin/time -p npm run build
  fi
  if [[ ! -f "$DIST_DIR/index.html" ]]; then
    for candidate in build out; do
      if [[ -f "$PROJECT_DIR/$candidate/index.html" ]]; then
        /usr/bin/time -p rm -rf "$DIST_DIR"
        /usr/bin/time -p cp -a "$PROJECT_DIR/$candidate" "$DIST_DIR"
        break
      fi
    done
  fi
  if [[ ! -f "$DIST_DIR/index.html" && -f "$PROJECT_DIR/index.html" ]]; then
    /usr/bin/time -p find "$PROJECT_DIR" -mindepth 1 -maxdepth 1 \
      ! -name dist ! -name .git ! -name node_modules \
      -exec cp -a -t "$DIST_DIR" -- {} +
  fi
elif [[ -f index.html ]]; then
  /usr/bin/time -p cp -a "$PROJECT_DIR/index.html" "$DIST_DIR/index.html"
fi

if [[ ! -f "$DIST_DIR/index.html" ]]; then
  echo "No built static app found. Add an index.html or a supported package build that produces dist/index.html." >&2
  exit 1
fi

# Small dependency-free static server; it remains in the foreground for the
# controller-owned tmux session and serves only files beneath dist/.
/usr/bin/time -p node - "$DIST_DIR" "$PORT" <<'NODE'
const fs = require('node:fs')
const path = require('node:path')
const http = require('node:http')
const root = path.resolve(process.argv[2])
const port = Number(process.argv[3])
const types = {'.html':'text/html; charset=utf-8','.css':'text/css; charset=utf-8','.js':'text/javascript; charset=utf-8','.mjs':'text/javascript; charset=utf-8','.json':'application/json; charset=utf-8','.svg':'image/svg+xml','.png':'image/png','.jpg':'image/jpeg','.webp':'image/webp','.ico':'image/x-icon','.woff2':'font/woff2'}
http.createServer((req, res) => {
  let pathname
  try { pathname = decodeURIComponent(new URL(req.url, 'http://localhost').pathname) } catch { res.writeHead(400).end('Bad request'); return }
  let file = path.resolve(root, '.' + pathname)
  if (!file.startsWith(root + path.sep) && file !== root) { res.writeHead(403).end('Forbidden'); return }
  try {
    if (fs.statSync(file).isDirectory()) file = path.join(file, 'index.html')
  } catch {}
  if (!fs.existsSync(file) || !fs.statSync(file).isFile()) file = path.join(root, 'index.html')
  fs.readFile(file, (error, data) => {
    if (error) { res.writeHead(404).end('Not found'); return }
    res.writeHead(200, {'Content-Type':types[path.extname(file)] || 'application/octet-stream','Cache-Control':'no-cache'})
    res.end(data)
  })
}).listen(port, '0.0.0.0', () => console.log(`Static app available on port ${port} from ${root}`))
NODE
