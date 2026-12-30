const path = require('path');
const {getDefaultConfig, mergeConfig} = require('@react-native/metro-config');

const sdkRoot = path.resolve(__dirname, '..', '..');
const sdkCore = path.join(sdkRoot, 'core');
const sdkRN = path.join(sdkRoot, 'react-native');
const appModules = path.resolve(__dirname, 'node_modules');

// react-native/ and core/ may have node_modules of their own (their tests need
// them), with another React and an older published core. The app must bundle
// neither: its own node_modules and the folders above are the only copies.
// Built from the real paths, so the checkout folder can have any name.
const under = dir =>
  new RegExp(`^${(dir + path.sep).replace(/[\\^$.*+?()[\]{}|/]/g, '\\$&')}.*`);

const config = {
  watchFolders: [sdkCore, sdkRN],
  resolver: {
    blockList: [
      under(path.join(sdkCore, 'node_modules')),
      under(path.join(sdkRN, 'node_modules')),
    ],
    extraNodeModules: new Proxy(
      {
        '@sellwild/react-native-sdk': sdkRN,
        '@sellwild/sdk-core': sdkCore,
      },
      {
        get: (target, name) =>
          name in target ? target[name] : path.join(appModules, String(name)),
      },
    ),
  },
};

module.exports = mergeConfig(getDefaultConfig(__dirname), config);
