// CloudFront Function (viewer request) for the public docs site, distribution E2I8MYVEM6ZX5R.
// 1. docs.sellwild.com is the site's address: requests to sdk.sellwild.com (its old
//    address) get a permanent redirect to the same path and query there.
// 2. The origin is the S3 website endpoint, which serves /guide/ios.html but not
//    /guide/ios. VitePress builds with cleanUrls, so its links have no .html: add it.
//    A folder without its slash (/guide, /web) is redirected to the folder.
function redirect(location) {
  return {
    statusCode: 301,
    statusDescription: 'Moved Permanently',
    headers: { location: { value: location } },
  };
}

function queryString(qs) {
  var parts = [];
  for (var key in qs) {
    var p = qs[key];
    var values = p.multiValue ? p.multiValue : [p];
    for (var i = 0; i < values.length; i++) {
      parts.push(values[i].value === '' ? key : key + '=' + values[i].value);
    }
  }
  return parts.length ? '?' + parts.join('&') : '';
}

function handler(event) {
  var request = event.request;
  var uri = request.uri;
  var host = request.headers.host ? request.headers.host.value : '';
  if (host === 'sdk.sellwild.com') {
    return redirect('https://docs.sellwild.com' + uri + queryString(request.querystring));
  }
  if (uri === '/guide' || uri === '/web') {
    return redirect(uri + '/');
  }
  var last = uri.substring(uri.lastIndexOf('/') + 1);
  if (last !== '' && last.indexOf('.') === -1) {
    request.uri = uri + '.html';
  }
  return request;
}
