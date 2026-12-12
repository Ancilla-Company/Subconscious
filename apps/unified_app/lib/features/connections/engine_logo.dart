import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/painting.dart';

/// The image of a connection's logo, loaded from the engine with the bearer token.
///
/// The engine fetches the service's own website icon and caches it (no third-party favicon
/// service is involved), so every platform, the web build and the browser extension included, shows
/// the same logo from one authenticated address. Null when there is no engine or no [logoPath]
/// (the caller then shows the kit's placeholder).
ImageProvider? engineLogoImage(RestEngineClient? client, String? logoPath) {
  if (client == null || logoPath == null || logoPath.isEmpty) return null;
  return NetworkImage(
    client.connectionLogoUri(logoPath).toString(),
    headers: <String, String>{
      if (client.token.isNotEmpty) 'Authorization': 'Bearer ${client.token}',
    },
  );
}
