// Everybody the owner wrote something down about: search, filter by tag,
// add somebody new. Each row opens their PersonPage.

import 'package:flutter/material.dart';

import '../services/i18n/core_i18n.dart';
import '../wapp/geoui/widgets/generated_avatar.dart';
import 'people_book.dart';
import 'person_page.dart';

class PeoplePage extends StatefulWidget {
  const PeoplePage({super.key, this.book});
  final PeopleBook? book;

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const PeoplePage()));

  @override
  State<PeoplePage> createState() => _PeoplePageState();
}

class _PeoplePageState extends State<PeoplePage> {
  late final PeopleBook _book = widget.book ?? PeopleBook.instance;
  final _query = TextEditingController();
  String? _tag;

  @override
  void initState() {
    super.initState();
    _book.revision.addListener(_redraw);
  }

  @override
  void dispose() {
    _book.revision.removeListener(_redraw);
    _query.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  void _open(String id) => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => PersonPage(anyId: id, book: _book),
      ));

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tags = _book.tags();
    if (_tag != null && !tags.contains(_tag)) _tag = null;
    final rows = _book.people(tag: _tag, query: _query.text);
    return Scaffold(
      appBar: AppBar(title: Text(tr('people.title'))),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => PersonPage(book: _book),
        )),
        icon: const Icon(Icons.person_add_alt),
        label: Text(tr('people.add')),
      ),
      body: !_book.available
          ? Center(child: Text(tr('people.unavailable')))
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: TextField(
                    controller: _query,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: tr('people.search'),
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                if (tags.isNotEmpty)
                  SizedBox(
                    height: 44,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        for (final t in tags)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: FilterChip(
                              label: Text(t),
                              selected: _tag == t,
                              onSelected: (on) =>
                                  setState(() => _tag = on ? t : null),
                            ),
                          ),
                      ],
                    ),
                  ),
                Expanded(
                  child: rows.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(tr('people.empty'),
                                textAlign: TextAlign.center,
                                style: TextStyle(color: cs.onSurfaceVariant)),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(bottom: 88),
                          itemCount: rows.length,
                          itemBuilder: (_, i) {
                            final p = rows[i];
                            final sub = [
                              p.mainId,
                              if (p.tags.isNotEmpty) p.tags.join(' · '),
                            ].join('   ');
                            return ListTile(
                              leading: GeneratedAvatar(seed: p.mainId, size: 40),
                              title: Text(
                                  p.nick.isNotEmpty ? p.nick : p.mainId,
                                  overflow: TextOverflow.ellipsis),
                              subtitle: Text(sub,
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: p.place != null
                                  ? Icon(Icons.place_outlined,
                                      size: 18, color: cs.onSurfaceVariant)
                                  : null,
                              onTap: () => _open(p.mainId),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}
