import AVFoundation
import CoreLocation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, CLLocationManagerDelegate {
  private var locationManager: CLLocationManager?
  private var savedServerUrl: String = ""
  private var savedToken: String = ""
  private var privacyBlurView: UIVisualEffectView?
  private var pcmEngine: AVAudioEngine?
  private var pcmPlayer: AVAudioPlayerNode?
  private var pcmFormat: AVAudioFormat?

  override func applicationWillResignActive(_ application: UIApplication) {
    // Instantly blur app preview in iOS App Switcher so nobody sees private chat thumbnails!
    if privacyBlurView == nil, let win = window {
      let blur = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
      blur.frame = win.bounds
      blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      win.addSubview(blur)
      privacyBlurView = blur
    }
    super.applicationWillResignActive(application)
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    privacyBlurView?.removeFromSuperview()
    privacyBlurView = nil
    super.applicationDidBecomeActive(application)
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: "com.pairchat.app/power",
        binaryMessenger: controller.binaryMessenger
      )
      channel.setMethodCallHandler { [weak self] call, result in
        guard let self = self else { return }
        if call.method == "startIosBackgroundLocation" {
          if let args = call.arguments as? [String: Any] {
            self.savedServerUrl = args["serverUrl"] as? String ?? ""
            self.savedToken = args["token"] as? String ?? ""
            UserDefaults.standard.set(self.savedServerUrl, forKey: "pome_native_server_url")
            UserDefaults.standard.set(self.savedToken, forKey: "pome_native_token")
          }
          self.startNativeBackgroundLocation()
          result(true)
        } else if call.method == "stopIosBackgroundLocation" {
          self.stopNativeBackgroundLocation()
          result(true)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }

      let audioChannel = FlutterMethodChannel(
        name: "pome/audio_out",
        binaryMessenger: controller.binaryMessenger
      )
      audioChannel.setMethodCallHandler { [weak self] call, result in
        guard let self = self else {
          result(false)
          return
        }
        switch call.method {
        case "start":
          result(self.startPcmAudio())
        case "write":
          if let typed = call.arguments as? FlutterStandardTypedData {
            self.writePcmAudio(typed.data)
          }
          result(true)
        case "stop":
          self.stopPcmAudio()
          result(true)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }

    // If iOS wakes the app in background due to a location event, resume native tracking only if logged in
    if launchOptions?[.location] != nil {
      savedServerUrl = UserDefaults.standard.string(forKey: "pome_native_server_url") ?? ""
      savedToken = UserDefaults.standard.string(forKey: "pome_native_token") ?? ""
      if !savedServerUrl.isEmpty && !savedToken.isEmpty {
        startNativeBackgroundLocation()
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // MARK: - Low-latency PCM16 playback for consented camera sessions

  private func startPcmAudio() -> Bool {
    if pcmEngine != nil { return true }
    guard let format = AVAudioFormat(
      commonFormat: .pcmFormatInt16,
      sampleRate: 16000,
      channels: 1,
      interleaved: true
    ) else { return false }
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .spokenAudio, options: [])
      try session.setActive(true, options: [])
      try engine.start()
      player.play()
    } catch {
      return false
    }
    pcmEngine = engine
    pcmPlayer = player
    pcmFormat = format
    return true
  }

  private func writePcmAudio(_ data: Data) {
    if pcmEngine == nil {
      _ = startPcmAudio()
    }
    guard let engine = pcmEngine, let player = pcmPlayer, let format = pcmFormat else { return }
    if !engine.isRunning {
      do {
        try engine.start()
        player.play()
      } catch {
        return
      }
    }
    let frameCount = data.count / MemoryLayout<Int16>.size
    guard frameCount > 0, let buffer = AVAudioPCMBuffer(
      pcmFormat: format,
      frameCapacity: AVAudioFrameCount(frameCount)
    ) else { return }
    buffer.frameLength = AVAudioFrameCount(frameCount)
    let byteCount = frameCount * MemoryLayout<Int16>.size
    data.withUnsafeBytes { raw in
      guard let src = raw.baseAddress,
            let dst = buffer.int16ChannelData?[0] else { return }
      memcpy(dst, src, byteCount)
    }
    player.scheduleBuffer(buffer, completionHandler: nil)
  }

  private func stopPcmAudio() {
    pcmPlayer?.stop()
    pcmEngine?.stop()
    pcmPlayer = nil
    pcmEngine = nil
    pcmFormat = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
  }

  private func startNativeBackgroundLocation() {
    if locationManager == nil {
      let manager = CLLocationManager()
      manager.delegate = self
      manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
      manager.distanceFilter = 5
      manager.pausesLocationUpdatesAutomatically = false
      manager.allowsBackgroundLocationUpdates = true
      if #available(iOS 11.0, *) {
        manager.showsBackgroundLocationIndicator = true
      }
      locationManager = manager
    }
    locationManager?.requestAlwaysAuthorization()
    locationManager?.startUpdatingLocation()
    locationManager?.startMonitoringSignificantLocationChanges()
  }

  private func stopNativeBackgroundLocation() {
    savedServerUrl = ""
    savedToken = ""
    UserDefaults.standard.removeObject(forKey: "pome_native_server_url")
    UserDefaults.standard.removeObject(forKey: "pome_native_token")
    locationManager?.allowsBackgroundLocationUpdates = false
    locationManager?.stopUpdatingLocation()
    locationManager?.stopMonitoringSignificantLocationChanges()
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let latest = locations.last else { return }
    let serverUrl = savedServerUrl.isEmpty
      ? (UserDefaults.standard.string(forKey: "pome_native_server_url") ?? "")
      : savedServerUrl
    let token = savedToken.isEmpty
      ? (UserDefaults.standard.string(forKey: "pome_native_token") ?? "")
      : savedToken
    guard !serverUrl.isEmpty, !token.isEmpty else { return }

    let cleanUrl = serverUrl.hasSuffix("/") ? String(serverUrl.dropLast()) : serverUrl
    guard let url = URL(string: "\(cleanUrl)/api/location") else { return }

    UIDevice.current.isBatteryMonitoringEnabled = true
    let batteryVal = UIDevice.current.batteryLevel >= 0 ? Int(UIDevice.current.batteryLevel * 100) : nil

    var payload: [String: Any] = [
      "lat": latest.coordinate.latitude,
      "lng": latest.coordinate.longitude,
      "accuracy": latest.horizontalAccuracy,
      "speed": max(latest.speed, 0),
      "heading": latest.course,
      "isBackground": UIApplication.shared.applicationState != .active
    ]
    if let battery = batteryVal {
      payload["battery"] = battery
    }

    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
    URLSession.shared.dataTask(with: req).resume()
  }
}
