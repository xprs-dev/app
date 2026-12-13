import 'dart:io';

import 'package:flutter/widgets.dart';

/// The JPEG or PNG at [path] on this device, decoded at most [width] wide;
/// null for anything else. Read and decoded off the UI thread by the
/// engine's image cache, like every image here.
ImageProvider? localImage(String path, {int width = 320}) {
  final p = path.toLowerCase();
  if (!path.startsWith('/') || !(p.endsWith('.jpg') || p.endsWith('.jpeg') || p.endsWith('.png'))) {
    return null;
  }
  return ResizeImage(FileImage(File(path)), width: width, allowUpscaling: false);
}
