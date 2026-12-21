# RailHost release keeps: entry points referenced from the manifest and
# Flutter embedding must survive R8 minification.
-keep class com.railhost.arifrenggy.** { *; }
-keep class io.flutter.** { *; }
-dontwarn io.flutter.**
-keep class com.termux.** { *; }
-dontwarn com.termux.**
