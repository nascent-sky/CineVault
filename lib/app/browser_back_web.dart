import 'dart:js_interop';

@JS('history.back')
external void goBrowserBack();

@JS('history.replaceState')
external void replaceBrowserState(JSAny? data, String title, String url);
@JS('location.replace')
external void replaceLocation(String url);
