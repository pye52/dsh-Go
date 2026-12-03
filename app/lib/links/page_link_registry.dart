import 'package:flutter/widgets.dart';

final _pages = <String, Widget Function()>{};

/// Registers a page supplied by the application entry point.
void registerPageLink(String id, Widget Function() page) => _pages[id] = page;

Iterable<String> get registeredPageLinkIds => _pages.keys;

Widget? buildRegisteredPage(String id) => _pages[id]?.call();
