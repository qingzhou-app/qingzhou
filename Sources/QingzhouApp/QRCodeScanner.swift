#if os(iOS)
import SwiftUI
import AVFoundation

/// iOS 二维码扫描视图。SwiftUI 包装 `AVCaptureSession`。
///
/// 使用注意：宿主 app 必须在 Info.plist 声明 `NSCameraUsageDescription`，
/// 否则首次启动相机会立刻 crash。当前 Apps/iOS/Info.plist 已写好。
public struct QRCodeScannerView: UIViewControllerRepresentable {
    public var onScan: (String) -> Void
    public var onError: ((String) -> Void)? = nil

    public init(onScan: @escaping (String) -> Void, onError: ((String) -> Void)? = nil) {
        self.onScan = onScan
        self.onError = onError
    }

    public func makeUIViewController(context: Context) -> ScannerViewController {
        let vc = ScannerViewController()
        vc.onScan = onScan
        vc.onError = onError
        return vc
    }

    public func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) { }

    private final class CaptureSessionBox: @unchecked Sendable {
        let session = AVCaptureSession()
        var isConfigured = false
    }

    public final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onScan: ((String) -> Void)?
        var onError: ((String) -> Void)?
        private let sessionBox = CaptureSessionBox()
        private let sessionQueue = DispatchQueue(label: "com.sbraveyoung.qingzhou.qr-session")
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var isViewVisible = false
        private var didEmitScan = false

        public override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            // 预览层在主线程提前挂载到同一个 AVCaptureSession；硬件输入/输出装配与启停全部串行落在 sessionQueue。
            let layer = AVCaptureVideoPreviewLayer(session: sessionBox.session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            previewLayer = layer
            checkAuthorizationAndSetupCamera()
        }

        public override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isViewVisible = true
            didEmitScan = false
            startSessionIfNeeded()
        }

        public override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isViewVisible = false
            let box = sessionBox
            sessionQueue.async {
                if box.session.isRunning {
                    box.session.stopRunning()
                }
            }
        }

        public override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        private func checkAuthorizationAndSetupCamera() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                configureCameraOnSessionQueue()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if granted {
                            self.configureCameraOnSessionQueue()
                        } else {
                            self.onError?(L("请在系统设置中允许访问相机"))
                        }
                    }
                }
            case .denied, .restricted:
                onError?(L("请在系统设置中允许访问相机"))
            @unknown default:
                onError?(L("请在系统设置中允许访问相机"))
            }
        }

        private func startSessionIfNeeded() {
            guard isViewVisible, !didEmitScan else { return }
            let box = sessionBox
            sessionQueue.async {
                guard box.isConfigured, !box.session.isRunning else { return }
                box.session.startRunning()
            }
        }

        /// 将耗时的 `AVCaptureDeviceInput` 初始化与 `addInput`/`addOutput` 全部串行移入 `sessionQueue`，
        /// 严守 AVFoundation 单队列串行契约并消除主线程弹窗卡顿。
        private func configureCameraOnSessionQueue() {
            let box = sessionBox
            sessionQueue.async { [weak self] in
                guard let self else { return }
                if box.isConfigured {
                    DispatchQueue.main.async { [weak self] in self?.startSessionIfNeeded() }
                    return
                }
                guard let device = AVCaptureDevice.default(for: .video) else {
                    DispatchQueue.main.async { [weak self] in self?.onError?(L("没有可用摄像头")) }
                    return
                }
                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    let output = AVCaptureMetadataOutput()
                    box.session.beginConfiguration()
                    guard box.session.canAddInput(input) else {
                        box.session.commitConfiguration()
                        DispatchQueue.main.async { [weak self] in self?.onError?(L("无法添加摄像头输入")) }
                        return
                    }
                    box.session.addInput(input)
                    guard box.session.canAddOutput(output) else {
                        box.session.commitConfiguration()
                        DispatchQueue.main.async { [weak self] in self?.onError?(L("无法添加 QR 输出")) }
                        return
                    }
                    box.session.addOutput(output)
                    output.setMetadataObjectsDelegate(self, queue: .main)
                    output.metadataObjectTypes = [.qr]
                    box.session.commitConfiguration()
                    box.isConfigured = true
                    DispatchQueue.main.async { [weak self] in
                        self?.previewLayer?.frame = self?.view.bounds ?? .zero
                        self?.startSessionIfNeeded()
                    }
                } catch {
                    box.session.commitConfiguration()
                    let errMsg = "\(error)"
                    DispatchQueue.main.async { [weak self] in self?.onError?(errMsg) }
                }
            }
        }

        // Swift 6：UIViewController 默认 @MainActor，但 AVFoundation 的 delegate 协议不是 ——
        // 所以这个方法要标 nonisolated，然后 hop 回 main 改 UI 状态。
        nonisolated public func metadataOutput(_ output: AVCaptureMetadataOutput,
                                                didOutput metadataObjects: [AVMetadataObject],
                                                from connection: AVCaptureConnection) {
            guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.didEmitScan else { return }
                self.didEmitScan = true
                let box = self.sessionBox
                self.sessionQueue.async {
                    if box.session.isRunning {
                        box.session.stopRunning()
                    }
                }
                self.onScan?(value)
            }
        }
    }
}
#endif
