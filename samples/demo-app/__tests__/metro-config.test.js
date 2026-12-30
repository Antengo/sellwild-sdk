const path = require('path');
const {describe, expect, it} = require('@jest/globals');
const {resolver} = require('../metro.config');

const sdkRoot = path.resolve(__dirname, '..', '..', '..');
const blocked = (...parts) =>
  resolver.blockList.some(re => re.test(path.join(sdkRoot, ...parts)));

describe('metro.config', () => {
  // A second, older core in the bundle has no setFailureContext: the app
  // crashed at launch in any checkout not named "sellwild-sdk".
  it("keeps the SDK folders' own node_modules out, whatever the checkout is called", () => {
    const core = ['node_modules', '@sellwild', 'sdk-core', 'dist', 'index.js'];
    expect(blocked('react-native', ...core)).toBe(true);
    expect(blocked('react-native/node_modules/react/index.js')).toBe(true);
    expect(blocked('core/node_modules/typescript/lib/typescript.js')).toBe(
      true,
    );
  });

  it('lets in the SDK, core and the app', () => {
    expect(blocked('core/dist/index.js')).toBe(false);
    expect(blocked('react-native/src/index.ts')).toBe(false);
    expect(blocked('samples/demo-app/node_modules/react/index.js')).toBe(false);
  });

  it('points both SDK packages at the folders of this checkout', () => {
    expect(resolver.extraNodeModules['@sellwild/sdk-core']).toBe(
      path.join(sdkRoot, 'core'),
    );
    expect(resolver.extraNodeModules['@sellwild/react-native-sdk']).toBe(
      path.join(sdkRoot, 'react-native'),
    );
  });
});
