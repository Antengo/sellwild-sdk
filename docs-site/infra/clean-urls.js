// CloudFront Function (viewer request) for sdk.sellwild.com, distribution E2I8MYVEM6ZX5R.
// The origin is the S3 website endpoint, which serves /guide/ios.html but not /guide/ios.
// VitePress builds with cleanUrls, so its links have no .html: add it here.
// A folder without its slash (/guide, /web) is redirected to the folder.
function handler(event) {
  var request = event.request;
  var uri = request.uri;
  if (uri === '/guide' || uri === '/web') {
    return {
      statusCode: 301,
      statusDescription: 'Moved Permanently',
      headers: { location: { value: uri + '/' } },
    };
  }
  var last = uri.substring(uri.lastIndexOf('/') + 1);
  if (last !== '' && last.indexOf('.') === -1) {
    request.uri = uri + '.html';
  }
  return request;
}
