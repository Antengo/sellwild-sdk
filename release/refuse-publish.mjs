// The packages' prepublishOnly in this repo: publishing from here would ship source.
console.error('Not from this folder: run `node release/npm-pack.mjs <dir>` and publish the folders it writes (RELEASING.md).')
process.exit(1)
