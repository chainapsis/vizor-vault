# Rust exports Java_com_keplr_vizor_vault_NativeBridge_* by name.
-keep,includedescriptorclasses class com.keplr.vizor.vault.NativeBridge { native <methods>; }
-keep,includedescriptorclasses class zxingcpp.BarcodeReader { native <methods>; }

# Flutter discovers the generated registrant by name. CameraX loads the
# default camera provider named in the merged manifest via reflection.
-keep class io.flutter.plugins.GeneratedPluginRegistrant {
    public static void registerWith(io.flutter.embedding.engine.FlutterEngine);
}
-keep class androidx.camera.camera2.Camera2Config$DefaultProvider {
    public <init>();
}
