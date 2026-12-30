/// Runs the module of a wapp in a process of its own (module_process.dart), for a
/// host without a window: the server, and the keeper of the `xprs` command.
library;

export 'src/module_child.dart' show moduleChildMain;
export 'src/module_process.dart';
export 'src/module_wire.dart';
export 'src/text_wapp_host.dart';
export 'src/torrents_wapp.dart';
export 'src/wapp_package.dart';
export 'src/wasm_host.dart';
