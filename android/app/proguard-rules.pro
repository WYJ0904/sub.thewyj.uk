# Consumer rules extracted from gomobile AAR (required because clash-core.jar is a plain JAR).
-keepattributes Exceptions,InnerClasses,Signature
-dontwarn go.**
-keep class go.** { *; }
-keep class com.follow.clash.core.** { *; }
-keep class sub.thewyj.uk.meridian.VpnOptions { *; }
-keep class sub.thewyj.uk.meridian.VpnRuntimeState { *; }
-keep class sub.thewyj.uk.meridian.VpnRunState { *; }
-keep class sub.thewyj.uk.meridian.VpnAccessControlMode { *; }
