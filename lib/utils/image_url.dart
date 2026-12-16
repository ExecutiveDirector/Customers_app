// lib/utils/image_url.dart
//
// Product/category images come from the backend as stored by vendors and
// admins, so they can be a full https URL, a server-relative path
// ("/uploads/products/x.jpg"), or a bad local "file:///uploads/..." path.
// Normalise them so Image.network never gets an unusable URI.

const String _assetHost = 'https://aquagas-backend.onrender.com';

/// Returns a loadable http(s) URL, or '' if [raw] cannot be one.
String normalizeImageUrl(String? raw) {
  var url = (raw ?? '').trim();
  if (url.isEmpty) return '';

  // "file:///uploads/..." was saved from a device path; the server path is
  // what follows "file://".
  if (url.startsWith('file://')) url = url.substring('file://'.length);

  if (url.startsWith('//')) return 'https:$url';
  if (url.startsWith('http://') || url.startsWith('https://')) return url;
  if (url.startsWith('/uploads/')) return '$_assetHost$url';
  if (url.startsWith('uploads/')) return '$_assetHost/$url';

  // Anything else (local device paths, "null", plain words) is not loadable.
  return '';
}


final RegExp _imageFileUri = RegExp(r'\.(jpe?g|png|gif|webp|bmp|avif|svg)\b', caseSensitive: false);

/// True for errors that are just "this product image could not be downloaded"
/// (dead/blocked third-party host, dropped connection, bad stored path). Each
/// image shows its own placeholder, so these are not crashes and are not worth
/// reporting to Sentry / Crashlytics.
bool isImageLoadNoise(Object? error) {
  final String text = '${error ?? ''}';
  if (text.contains('NetworkImageLoadException') ||
      text.contains('No host specified in URI file:')) {
    return true;
  }
  // Raw network failures thrown by the image HTTP client, e.g.
  // "HttpException: Connection closed before full header was received,
  //  uri = https://host/.../photo.jpeg". Only when the target is an image file.
  final bool network = text.contains('HttpException') ||
      text.contains('ClientException') ||
      text.contains('SocketException') ||
      text.contains('HandshakeException') ||
      text.contains('TlsException');
  return network && _imageFileUri.hasMatch(text);
}
