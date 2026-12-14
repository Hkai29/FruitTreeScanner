#if DEBUG && os(iOS)
import ARKit
import AVFoundation
import SwiftUI
import CoreVideo
import simd

@main
struct ReplayProbeApp: App {
    @StateObject private var recorder = DeviceRecorder()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("枝条复核 · 调试版").font(.title.bold())
                    Text("横置，手机顶部朝左。镜头水平对准两区中点，固定至首帧提示后再水平侧移 20–30 厘米。开始后采集 12 帧原始深度，最长 15 秒。")
                    Text("首帧相机左 15 cm 放竖枝，右 15 cm 留空，均距前方 1 m。两区宽 16、高 40、深 16 cm。反光板放在空区后方至少 20 cm。未实测对齐时区域标签无效。")
                    Text("仅在内存处理。无照片、位置、轨迹或点云文件保存和上传。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(recorder.status).monospacedDigit()
                    Button(recorder.busy ? "停止并清除" : "开始一次测试") {
                        if recorder.busy { recorder.cancel() } else { recorder.start() }
                    }.buttonStyle(.borderedProminent)
                }
                .padding(24)
            }
            .onDisappear { recorder.cancel() }
            .onChange(of: phase) { value in
                if value == .background { recorder.cancel() }
            }
        }
    }
}

private final class DeviceRecorder: NSObject, ObservableObject, ARSessionDelegate {
    // UI-only state is read and written on main. Camera and CPU replay state
    // below it are confined to the private serial delegate queue.
    @Published private(set) var status = "待开始"
    @Published private(set) var busy = false
    private var request: UUID?
    private let queue = DispatchQueue(label: "debug.raw-depth.replay", qos: .userInitiated)
    private var active: ARSession?
    private var replay: RawDepthReplay?
    private var runID: UUID?
    private var lastAccepted: TimeInterval?
    private var anchor: RegionFrame?
    private var lateral: Float = 0
    private var drift: Float = 0
    private var clipped = false
    private var accepted = 0
    private static let frameLimit = 12

    func start() {
        guard !busy else { return }
        guard ARWorldTrackingConfiguration.isSupported,
              ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else {
            status = "需要支持原始场景深度的 LiDAR 真机。"
            return
        }
        let id = UUID()
        request = id
        busy = true
        status = "等待相机授权…"
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.request == id else { return }
                guard granted else {
                    self.request = nil
                    self.busy = false
                    self.status = "相机未授权，未采集。"
                    return
                }
                self.status = "等待稳定跟踪和原始深度…"
                self.queue.async { [weak self] in self?.begin(id) }
            }
        }
    }

    func cancel() {
        guard busy else { return }
        request = nil
        status = "已停止，未保存数据。"
        busy = false
        queue.async { [weak self] in self?.discard() }
    }

    private func begin(_ id: UUID) {
        discard()
        let session = ARSession()
        active = session
        runID = id
        replay = RawDepthReplay(capacity: Self.frameLimit * 12_288, budget: 60_000)
        session.delegateQueue = queue
        session.delegate = self
        let config = ARWorldTrackingConfiguration()
        config.frameSemantics = [.sceneDepth]
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.runID == id else { return }
            self.stop("未在 15 秒内取得 12 帧有效原始深度，已清除。")
        }
    }

    private func discard() {
        active?.delegate = nil
        active?.pause()
        active = nil
        replay = nil
        runID = nil
        anchor = nil
        lateral = 0
        drift = 0
        clipped = false
        accepted = 0
        lastAccepted = nil
    }

    private func post(_ message: String, id: UUID, done: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.request == id else { return }
            self.status = message
            if done {
                self.request = nil
                self.busy = false
            }
        }
    }

    private func stop(_ message: String) {
        guard let id = runID else { return }
        discard()
        post(message, id: id, done: true)
    }

    func sessionWasInterrupted(_ session: ARSession) {
        if active === session { stop("跟踪中断，已清除本次采集。") }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        if active === session { stop("相机会话失败，已清除本次采集。") }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard active === session, let id = runID, let replay else { return }
        guard case .normal = frame.camera.trackingState else {
            if accepted > 0 { stop("跟踪不稳定，已清除。请重新开始。") }
            return
        }
        if let last = lastAccepted {
            guard frame.timestamp >= last else {
                stop("采集时钟异常，已清除。")
                return
            }
            guard frame.timestamp - last >= 0.24 else { return }
        }
        // Never substitute a smoothed map or retain ARFrame/CVPixelBuffer.
        guard let data = frame.sceneDepth, let confidence = data.confidenceMap,
              let points = Self.returns(frame, data.depthMap, confidence),
              !points.isEmpty else { return }
        let t = frame.camera.transform.columns.3
        let view = ViewLedger.View(timestamp: frame.timestamp,
                                   camera: SIMD3(t.x, t.y, t.z), trusted: true)
        guard replay.append(view: view, points: points) else {
            stop("原始帧或记录状态无效，已清除。")
            return
        }
        let pose = frame.camera.transform
        func axis(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x,v.y,v.z) }
        let basis = RegionFrame(origin: view.camera, right: axis(pose.columns.0),
                                up: axis(pose.columns.1), back: axis(pose.columns.2))
        guard basis.valid else { stop("姿态无效，已清除。"); return }
        if anchor == nil {
            guard basis.up.y > 0.999 else {
                stop("请把手机顶部朝左横置，保持镜头水平后重试。")
                return
            }
            anchor = basis
        }
        guard let rig = anchor else { return }
        let displacement = rig.local(view.camera)
        lateral = max(lateral, abs(displacement.x))
        drift = max(drift, abs(displacement.y), abs(displacement.z))
        // Conservative pinhole check, not a visibility or occlusion guarantee.
        let k = frame.camera.intrinsics
        let size = frame.camera.imageResolution
        for x in [Float(-0.23), 0.23] {
            for y in [Float(-0.2), 0.2] {
                for z in [Float(-1.08), -0.92] {
                    let p = rig.origin + rig.right*x + rig.up*y + rig.back*z
                    let q = basis.local(p)
                    let h = k * SIMD3<Float>(q.x, -q.y, -q.z)
                    if !(h.z > 0 && h.x >= 0 && h.y >= 0 &&
                         h.x < Float(size.width)*h.z && h.y < Float(size.height)*h.z) {
                        clipped = true
                    }
                }
            }
        }
        lastAccepted = frame.timestamp
        accepted += 1
        guard accepted == Self.frameLimit else {
            post("首帧已锁定，请侧移。原始深度：\(accepted) / \(Self.frameLimit)", id: id, done: false)
            return
        }
        // Stop submission and detach before running CPU work on the same
        // serial queue, after returning the last frame to ARKit.
        session.delegate = nil
        session.pause()
        active = nil
        post("已停止相机，正在复核…", id: id, done: false)
        queue.async { [weak self] in
            guard let self, self.runID == id else { return }
            let started = DispatchTime.now().uptimeNanoseconds
            guard let rig = self.anchor, let report = self.replay?.finish(regions: rig, sensitivity: true), report.regions.count == 2 else {
                self.stop("未得到有效快照，已清除。")
                return
            }
            let elapsed = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            func row(_ c: RegionCount) -> String {
                "\(c.winners) / \(c.strict) / \(c.proposed) / \(c.supported) / \(c.retained)"
            }
            let warning = self.clipped || self.lateral < 0.2 || self.lateral > 0.3 ||
                self.drift > 0.05 || report.regions[0].winners < 10
            let diagnostic = warning ? "对照条件不足，仅供排查" : "仍需人工核实摆位及遮挡"
            self.stop("""
            正常跟踪 12 帧 · 最大侧移 \(String(format: "%.1f", self.lateral*100)) cm
            最大纵向或垂直偏移 \(String(format: "%.1f", self.drift*100)) cm
            视野越界：\(self.clipped ? "是" : "未检出") · \(diagnostic)
            优胜 / 严格 / 建议补回 / 支持补回 / 最终
            枝区：\(row(report.regions[0]))
            空区：\(row(report.regions[1]))
            3 / 5 / 8 mm 支持补回（最终仍用 5 mm）
            枝区：\(report.regions[0].supported3) / \(report.regions[0].supported) / \(report.regions[0].supported8)
            空区：\(report.regions[1].supported3) / \(report.regions[1].supported) / \(report.regions[1].supported8)
            仅测阈值敏感性，不是配准误差。空区零点也可能是未观测。
            环形缓冲点：\(report.rawCount)
            体素优胜点：\(report.winnerSlots.count)
            严格去噪保留：\(report.strictSlots.count)
            几何建议补回：\(report.proposedSlots.count)
            多视角支持补回：\(report.confirmedSlots.count)
            最终保留：\(report.retainedSlots.count)
            离线复核耗时：\(elapsed) 毫秒
            这不是准确率，需标注实测对照。
            """)
        }
    }

    private static func returns(
        _ frame: ARFrame, _ depth: CVPixelBuffer, _ confidence: CVPixelBuffer
    ) -> [ViewLedger.Return]? {
        let width = CVPixelBufferGetWidth(depth)
        let height = CVPixelBufferGetHeight(depth)
        let ds = CVPixelBufferGetBytesPerRow(depth)
        let cs = CVPixelBufferGetBytesPerRow(confidence)
        guard (1...4096).contains(width), (1...4096).contains(height),
              CVPixelBufferGetWidth(confidence) == width,
              CVPixelBufferGetHeight(confidence) == height,
              CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence) == kCVPixelFormatType_OneComponent8,
              ds >= width * 4, ds.isMultiple(of: 4), cs >= width,
              CVPixelBufferLockBaseAddress(depth, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depth, .readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
        guard let dp = CVPixelBufferGetBaseAddress(depth)?.assumingMemoryBound(to: Float.self),
              let cp = CVPixelBufferGetBaseAddress(confidence)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let inverse = frame.camera.intrinsics.inverse
        let pose = frame.camera.transform
        let size = frame.camera.imageResolution
        var step = 1
        let cap = 12_288
        while ((width + step - 1) / step) * ((height + step - 1) / step) > cap { step += 1 }
        var result: [ViewLedger.Return] = []
        result.reserveCapacity(cap)
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let z = dp[y * (ds / 4) + x]
                let level = cp[y * cs + x]
                guard (level == 1 || level == 2), z.isFinite, (0.25...5).contains(z) else { continue }
                let pixel = SIMD3<Float>(
                    RawDepthReplay.imagePixel(x, source: width, target: Float(size.width)),
                    RawDepthReplay.imagePixel(y, source: height, target: Float(size.height)), 1
                )
                guard let camera = ImageCameraCoordinateSpace.cameraPoint(
                    imagePoint: pixel, depth: z, inverseIntrinsics: inverse
                ), let world = ImageCameraCoordinateSpace.worldPoint(
                    cameraPoint: camera, transform: pose
                ) else { continue }
                result.append(ViewLedger.Return(position: world, confidence: Float(level)))
            }
        }
        return result
    }
}
#endif
