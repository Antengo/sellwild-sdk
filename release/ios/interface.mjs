// The .swiftinterface is what an app's compiler reads instead of our source.
//
// Older compilers write each of our types with the module's name in front:
// SellwildSDK.SellwildConfig. But the module SellwildSDK also has a type
// SellwildSDK, so an app's compiler looks for SellwildConfig inside that type
// and fails. Inside the module the plain name means the same.
export function plainNames (text, module) {
  return text.replace(new RegExp(`(?<![\\w.])${module}\\.(?=\\w)`, 'g'), '')
}
