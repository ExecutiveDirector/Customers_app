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
