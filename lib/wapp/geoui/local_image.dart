// A picture kept on this device (a torrent's thumbnail taken out of its
// catalog), drawn bounded: native platforms read the file, the web has none.
export 'local_image_none.dart' if (dart.library.io) 'local_image_io.dart';
