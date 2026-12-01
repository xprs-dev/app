/*
 * hal_collections on the web: no collections there (they are zx archives,
 * which the web build does not compile). The list is empty, nothing is made
 * here, and every other request is refused.
 */

({int code, Object? value}) halCollectionsRequest(Map<String, dynamic> req) =>
    switch ((req['op'] ?? '').toString()) {
      'list' => (code: 0, value: const <Object?>[]),
      'caps' => (code: 0, value: const {'write': false}),
      _ => (code: -1, value: null),
    };
