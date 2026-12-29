/*
 * A video or a song from an address on this device, which may still be
 * downloading behind it (torrent_play_io.dart in the core). The phone's own
 * decoder plays it; what that cannot, goes to the person's player.
 */
import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/files/open_path.dart';
import '../../services/i18n/core_i18n.dart';
import 'hw_video_player.dart';

class MediaPlayPage extends StatefulWidget {
  const MediaPlayPage(
      {super.key, required this.url, required this.name, required this.type});
  final Uri url;
  final String name, type;

  @override
  State<MediaPlayPage> createState() => _MediaPlayPageState();
}

class _MediaPlayPageState extends State<MediaPlayPage> {
  bool _failed = false;

  void _other() => unawaited(openUrlWithSystem(widget.url, widget.type));

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: Text(widget.name, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
                icon: const Icon(Icons.open_in_new),
                tooltip: tr('geoui.video.other_player'),
                onPressed: _other),
          ],
        ),
        body: SafeArea(
          child: _failed
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(tr('geoui.video.cannot'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70)),
                      const SizedBox(height: 16),
                      FilledButton(
                          onPressed: _other,
                          child: Text(tr('geoui.video.other_player'))),
                    ]),
                  ),
                )
              : HwVideoPlayer(
                  url: widget.url,
                  ext: widget.name.split('.').last,
                  audio: true,
                  onFailed: (_) => setState(() => _failed = true),
                ),
        ),
      );
}
