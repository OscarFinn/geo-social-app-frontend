import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  // Retained for the app's whole lifetime per MapTexture.swift's init doc: the
  // frame-ready callback context handed to map_set_frame_ready_callback is
  // borrow-for-lifetime, so this object must outlive every MapEngine it creates.
  private var mapTexture: MapTexture?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let registrar = engineBridge.applicationRegistrar
    let lifecycleChannel = FlutterMethodChannel(
      name: "patina-map/lifecycle", binaryMessenger: registrar.messenger())
    mapTexture = MapTexture(
      lifecycleChannel: lifecycleChannel, textureRegistry: registrar.textures())
  }
}
