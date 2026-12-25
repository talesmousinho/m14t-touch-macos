import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.hid
import os

/// Orchestrates the M14t USB HID digitizer, live display tracking, multi-touch
/// `GestureEngine`, and `MouseEmitter`.
public final class HIDTouchDriver {

    public private(set) var config: TouchConfig
    private let emitter = MouseEmitter()
    private let gestureEngine: GestureEngine

    // IOKit HID state
    private var manager: IOHIDManager?

    private struct FingerSlotKey: Hashable {
        let device: UnsafeMutableRawPointer
        let reportID: UInt32
        let collectionCookie: IOHIDElementCookie
    }

    private struct FingerSlotState {
        var slotID: Int
        var tipSwitch: Bool = false
        var isConfident: Bool = true
        var rawX: Double = 0
        var rawY: Double = 0
        var hasX: Bool = false
        var hasY: Bool = false
        var maxX: Double = HID.Hardware.touchMaxX
        var maxY: Double = HID.Hardware.touchMaxY
    }

    private struct StylusState {
        var tipSwitch: Bool = false
        var barrelSwitch: Bool = false
        var secondaryBarrelSwitch: Bool = false
        var eraser: Bool = false
        var invert: Bool = false
        var inRange: Bool = false
        var rawX: Double = 0
        var rawY: Double = 0
        var maxX: Double = HID.Hardware.penMaxX
        var maxY: Double = HID.Hardware.penMaxY
        var rawPressure: Double = 0
        var maxPressure: Double = HID.Hardware.penMaxPressure
        var tiltX: Double = 0
        var tiltY: Double = 0
        var dirty: Bool = false
    }

    private var fingerSlots: [FingerSlotKey: FingerSlotState] = [:]
    private var stylusState = StylusState()
    private var reportParser = HIDReportParser()
    private var pendingRawStylusSample: StylusSample?
    private var hasReceivedRawStylusReport = false
    private var lastNativeStylusReportTime: TimeInterval = -100
    private var lastStylusPacketTime: TimeInterval = -100
    private var lastTouchOrStylusActivityTime: TimeInterval = -100
    private var frameFlushScheduled = false
    private var previousActiveFingerCount = 0
    private var isTouchActive = false
    private var hasAppliedResolutionPreset = false

    // Display & Coordinate mapping state
    private var calibration: CalibrationData = .m14tFactory
    private var mapper: CoordinateMapper
    private var displayObserver: DisplayReconfigurationObserver?
    private var currentDisplay: DisplayInfo?
    private var pinnedDisplayUUID: String?
    private var hasLoggedDisplayPaused = false
    private var observed = ObservedRange()

    // Cursor Auto-Return & Global Event Tap state (shared safely with dedicated interactive tap thread)
    private struct GlobalTapState {
        var stylusEnabled: Bool = true
        var returnCursorToMainDisplay: Bool = false
        var debugMode: Bool = false
        var isTouchActive: Bool = false
        var isStylusInRange: Bool = false
        var lastStylusPacketTime: TimeInterval = -100
        var lastTouchOrStylusActivityTime: TimeInterval = -100
        var cursorMovedByTouchToExternal: Bool = false
        var lastMainDisplayPosition: CGPoint? = nil
        var mainDisplayBounds: CGRect = .zero
        var isPointerTapEnabled: Bool = false
    }

    private var tapStateLock = os_unfair_lock_s()
    private var tapState = GlobalTapState()
    private var cursorMovedByTouchToExternal = false
    private var lastMainDisplayPosition: CGPoint?
    private var tabletEventTap: CFMachPort?
    private var tabletEventTapSource: CFRunLoopSource?
    private var pointerEventTap: CFMachPort?
    private var pointerEventTapSource: CFRunLoopSource?
    private var eventTapRunLoop: CFRunLoop?
    private var eventTapThread: Thread?
    private var eventTapDoneSemaphore: DispatchSemaphore?
    private var activeTabletTapMask: CGEventMask = 0
    private var activePointerTapMask: CGEventMask = 0
    private var stylusTapCooldownWorkItem: DispatchWorkItem?

    // On-demand timers for stationary long-press / stylus timeout and initial TCC permission grant polling
    private var holdTimer: DispatchSourceTimer?
    private var permissionTimer: DispatchSourceTimer?
    private var isAccessibilityTrusted = false
    private var isInputMonitoringTrusted = false
    private var isHidOpen = false
    private var lastSavedDaemonState: DaemonState?
    private var lastReportedPermissions: (ax: Bool, im: Bool)?

    var isHoldWatchdogActive: Bool { holdTimer != nil }
    var isPointerTapCurrentlyEnabled: Bool { withTapLock { tapState.isPointerTapEnabled } }

    public private(set) var isRunning = false
    public var onPermissionStateChanged: ((_ accessibility: Bool, _ inputMonitoring: Bool) -> Void)?
    public var onLog: ((String) -> Void)?

    public var isAccessibilityPermissionGranted: Bool { isAccessibilityTrusted }
    public var isInputMonitoringPermissionGranted: Bool { isInputMonitoringTrusted && isHidOpen }

    public init(config: TouchConfig) {
        self.config = config
        self.pinnedDisplayUUID = config.displayUUID
        self.gestureEngine = GestureEngine(config: config)
        self.mapper = CoordinateMapper(
            calibration: .m14tFactory,
            displayBounds: .zero,
            invertX: config.invertX,
            invertY: config.invertY,
            rotationDegrees: 0
        )
        refreshTargetDisplay(logUpdate: false)
    }

    deinit {
        stop()
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true

        refreshTargetDisplay(logUpdate: true)

        let observer = DisplayReconfigurationObserver { [weak self] in
            self?.refreshTargetDisplay(logUpdate: true)
        }
        observer.start()
        self.displayObserver = observer

        openHIDManager()
        startPermissionMonitor()
        syncTapState()
        setupCursorAutoReturnTap()
    }

    private func openHIDManager() {
        if let existing = self.manager {
            IOHIDManagerUnscheduleFromRunLoop(existing, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(existing, IOOptionBits(kIOHIDOptionsTypeNone))
            self.manager = nil
        }

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDDeviceUsagePageKey: HID.Page.digitizer.rawValue,
            kIOHIDDeviceUsageKey: HID.Digitizer.touchScreen.rawValue
        ] as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            HIDTouchDriver.from(ctx).deviceConnected(device)
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            HIDTouchDriver.from(ctx).deviceRemoved(device)
        }, context)

        IOHIDManagerRegisterInputReportCallback(manager, { ctx, _, _, type, reportID, reportPtr, reportLength in
            guard type == kIOHIDReportTypeInput, reportLength > 0 else { return }
            HIDTouchDriver.from(ctx).handleRawInputReport(
                reportID: UInt8(truncatingIfNeeded: reportID),
                reportPtr: reportPtr,
                length: reportLength
            )
        }, context)

        IOHIDManagerRegisterInputValueCallback(manager, { ctx, _, _, value in
            HIDTouchDriver.from(ctx).handleInputValue(value)
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)

        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if result == kIOReturnSuccess {
            isHidOpen = true
            log("✅ Listening for M14t multi-touch & Smart Pencil events…")
        } else {
            isHidOpen = false
            log("⚠️  IOHIDManagerOpen returned \(String(format: "0x%08X", UInt32(bitPattern: result)))")
            log("   Grant 'Input Monitoring' in System Settings → Privacy & Security → Input Monitoring.")
        }
        updateDaemonState()
    }

    public func stop() {
        cancelActiveGestures()
        tearDownCursorAutoReturnTap()
        stopHoldWatchdog()
        stopPermissionMonitor()
        displayObserver?.stop()
        displayObserver = nil

        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            self.manager = nil
        }
        hasReceivedRawStylusReport = false
        isHidOpen = false
        isRunning = false
        fingerSlots.removeAll()
        syncTapState()
    }

    private func cancelActiveGestures() {
        pendingRawStylusSample = nil
        stylusState.dirty = false
        clearActiveFingerSlots()
        let releaseActions = gestureEngine.reset()
        if !releaseActions.isEmpty {
            emitter.execute(releaseActions)
        }
        isTouchActive = false
        stopHoldWatchdog()
        syncTapState()
    }

    @inline(__always)
    private func withTapLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&tapStateLock)
        defer { os_unfair_lock_unlock(&tapStateLock) }
        return body()
    }

    private func syncTapState() {
        let stylusEnabled = config.stylusEnabled
        let autoReturn = config.returnCursorToMainDisplay
        let debug = config.debugMode
        let touchActive = isTouchActive
        let stylusInRange = gestureEngine.isStylusInRange
        let stylusPacketTime = lastStylusPacketTime
        let activityTime = lastTouchOrStylusActivityTime
        withTapLock {
            tapState.stylusEnabled = stylusEnabled
            tapState.returnCursorToMainDisplay = autoReturn
            tapState.debugMode = debug
            tapState.isTouchActive = touchActive
            tapState.isStylusInRange = stylusInRange
            tapState.lastStylusPacketTime = stylusPacketTime
            tapState.lastTouchOrStylusActivityTime = activityTime
        }
        refreshPointerTapEnablement()
    }

    private static func from(_ ctx: UnsafeMutableRawPointer?) -> HIDTouchDriver {
        Unmanaged<HIDTouchDriver>.fromOpaque(ctx!).takeUnretainedValue()
    }

    // MARK: - Accessibility & Input Monitoring Permission Monitor

    private func updateDaemonState(trustedAX: Bool? = nil, trustedIM: Bool? = nil) {
        let ax = trustedAX ?? AXIsProcessTrusted()
        let rawIM = trustedIM ?? (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)
        let effectiveIM = rawIM && isHidOpen
        let binaryPath = CommandLine.arguments.first ?? "m14ttouch"
        let state = DaemonState(
            pid: Int(ProcessInfo.processInfo.processIdentifier),
            isAccessibilityTrusted: ax,
            isInputMonitoringTrusted: effectiveIM,
            binaryPath: binaryPath,
            activeConfig: config
        )

        if lastSavedDaemonState?.hasSameRuntimeState(as: state) != true {
            lastSavedDaemonState = state
            DispatchQueue.global(qos: .utility).async {
                DaemonStateStore.save(state)
            }
        }

        if lastReportedPermissions?.ax != ax || lastReportedPermissions?.im != effectiveIM {
            lastReportedPermissions = (ax, effectiveIM)
            onPermissionStateChanged?(ax, effectiveIM)
        }
    }

    public func recheckPermissions() {
        let trustedAXNow = AXIsProcessTrusted()
        let trustedIMNow = (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)

        if trustedIMNow && (!isInputMonitoringTrusted || !isHidOpen) {
            isInputMonitoringTrusted = true
            log("✅ Input Monitoring permission granted — opening M14t HID digitizer!")
            openHIDManager()
        } else if !trustedIMNow && isInputMonitoringTrusted {
            isInputMonitoringTrusted = false
        }

        if trustedAXNow && !isAccessibilityTrusted {
            isAccessibilityTrusted = true
            log("✅ Accessibility permission granted — pointer & trackpad gestures active!")
            setupCursorAutoReturnTap()
        } else if !trustedAXNow && isAccessibilityTrusted {
            isAccessibilityTrusted = false
            tearDownCursorAutoReturnTap()
        }

        updateDaemonState(trustedAX: trustedAXNow, trustedIM: trustedIMNow)
        updatePermissionPollingSchedule()
    }

    private func startPermissionMonitor() {
        isAccessibilityTrusted = AXIsProcessTrusted()
        isInputMonitoringTrusted = (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)
        updateDaemonState(trustedAX: isAccessibilityTrusted, trustedIM: isInputMonitoringTrusted)

        if isAccessibilityTrusted {
            log("✅ Accessibility permission active")
            setupCursorAutoReturnTap()
        } else {
            log("⏳ Waiting for Accessibility permission in System Settings → Privacy & Security → Accessibility…")
            if config.promptForAccessibility {
                let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
        }

        if isInputMonitoringTrusted && isHidOpen {
            log("✅ Input Monitoring permission active")
        } else {
            log("⏳ Waiting for Input Monitoring permission in System Settings → Privacy & Security → Input Monitoring…")
            if config.promptForAccessibility {
                _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            }
        }

        updatePermissionPollingSchedule()
    }

    /// Polls TCC every 2s ONLY while Accessibility or Input Monitoring is still pending.
    /// Once both permissions and HID open succeed, cancels background TCC polling completely.
    private func updatePermissionPollingSchedule() {
        guard isRunning else {
            stopPermissionMonitor()
            return
        }

        let allReady = isAccessibilityTrusted && isInputMonitoringTrusted && isHidOpen
        if allReady {
            stopPermissionMonitor()
            return
        }

        guard permissionTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2))
        timer.setEventHandler { [weak self] in
            self?.recheckPermissions()
        }
        self.permissionTimer = timer
        timer.resume()
    }

    private func stopPermissionMonitor() {
        permissionTimer?.cancel()
        permissionTimer = nil
    }

    // MARK: - Display Resolution & Hotplug

    public func refreshTargetDisplay(logUpdate: Bool) {
        let displays = DisplayResolver.all()
        let explicitUUID = config.displayUUID
        let resolved: DisplayInfo?
        if let explicitUUID, !explicitUUID.isEmpty {
            resolved = DisplayResolver.resolve(
                forIndex: config.displayIndex,
                uuid: explicitUUID,
                preferAutoDetectM14t: false,
                displays: displays
            )
        } else if config.autoDetectM14tDisplay, let m14t = displays.first(where: { $0.isM14t }) {
            resolved = m14t
        } else {
            resolved = DisplayResolver.resolve(
                forIndex: config.displayIndex,
                uuid: pinnedDisplayUUID,
                preferAutoDetectM14t: false,
                displays: displays
            )
        }

        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        withTapLock {
            tapState.mainDisplayBounds = mainBounds
        }

        guard var target = resolved else {
            let hadDisplay = (currentDisplay != nil)
            if hadDisplay {
                cancelActiveGestures()
            }
            currentDisplay = nil
            mapper.displayBounds = .zero
            if logUpdate && (hadDisplay || !hasLoggedDisplayPaused) {
                hasLoggedDisplayPaused = true
                let identity = pinnedDisplayUUID ?? "index \(config.displayIndex)"
                log("⏸️  Target display (\(identity)) disconnected or unavailable; touch input paused")
            }
            return
        }

        hasLoggedDisplayPaused = false
        if pinnedDisplayUUID == nil && !target.uuid.isEmpty {
            pinnedDisplayUUID = target.uuid
        }

        if !hasAppliedResolutionPreset, config.displayResolutionPreset != .systemDefault {
            hasAppliedResolutionPreset = true
            switch DisplayResolver.applyResolutionPreset(config.displayResolutionPreset, to: target.id) {
            case .success(let msg):
                if logUpdate { log("📐 \(msg)") }
                if let updated = DisplayResolver.resolve(
                    forIndex: config.displayIndex,
                    uuid: pinnedDisplayUUID,
                    preferAutoDetectM14t: config.autoDetectM14tDisplay
                ) {
                    target = updated
                }
            case .failure(let err):
                if logUpdate { log("⚠️  Display resolution switch failed: \(err.localizedDescription)") }
            }
        }

        let changed = (currentDisplay != target)
        if changed && currentDisplay != nil {
            // Release any held click/drag/scroll in the previous coordinate space before remapping.
            cancelActiveGestures()
        }
        currentDisplay = target
        mapper.displayBounds = target.bounds
        mapper.rotationDegrees = target.rotationDegrees

        if logUpdate && changed {
            let tag = target.isM14t ? "M14t auto-detected" : (target.isMain ? "main" : "external")
            let dpiTag = target.isHiDPI
                ? "2x HiDPI (\(target.pixelWidth)×\(target.pixelHeight) px)"
                : "1x (\(target.pixelWidth)×\(target.pixelHeight) px)"
            log(
                "🖥️  Target display [\(target.index)] \"\(target.name)\" (\(tag)): " +
                "\(Int(target.bounds.width))×\(Int(target.bounds.height)) [\(dpiTag)] " +
                "@ (\(Int(target.bounds.minX)),\(Int(target.bounds.minY))) " +
                "rot=\(target.rotationDegrees)°"
            )
        }
    }

    // MARK: - Device Callbacks

    private func deviceConnected(_ device: IOHIDDevice) {
        let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Unknown"
        let vendor = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int ?? 0
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
        let maxInput = IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? Int ?? 0

        log("🔌 Connected: \"\(name)\"  VID 0x\(hex(vendor))  PID 0x\(hex(product))  maxReport=\(maxInput)B")

        if HID.Hardware.wacomVendorIDs.contains(vendor), maxInput >= 18 {
            ensureWacomStylusAndTouchMode(for: device)
        }

        refreshTargetDisplay(logUpdate: true)
        resolveCalibration()
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        log("🔌 Touch device disconnected")
        let devPtr = Unmanaged.passUnretained(device).toOpaque()
        pendingRawStylusSample = nil
        hasReceivedRawStylusReport = false
        fingerSlots = fingerSlots.filter { $0.key.device != devPtr }
        let releaseActions = gestureEngine.reset()
        emitter.execute(releaseActions)
        isTouchActive = false
        previousActiveFingerCount = 0
        stopHoldWatchdog()
        syncTapState()
    }

    /// Queries the Wacom M14t mode feature report (`0x02`) on connect so active pen
    /// and multi-touch reporting remain awake across sleep/wake and restarts.
    private func ensureWacomStylusAndTouchMode(for device: IOHIDDevice) {
        var modeBuf: [UInt8] = [HID.ReportID.wacomModeFeature, 0x00]
        var len: CFIndex = modeBuf.count
        let getRes = IOHIDDeviceGetReport(
            device,
            kIOHIDReportTypeFeature,
            CFIndex(HID.ReportID.wacomModeFeature),
            &modeBuf,
            &len
        )
        if getRes == kIOReturnSuccess, len >= 2, config.debugMode {
            log("🔧 Wacom Feature 0x02 mode=\(modeBuf[1])")
        }
    }

    private func handleRawInputReport(reportID: UInt8, reportPtr: UnsafeMutablePointer<UInt8>, length: CFIndex) {
        let isNativePenReport = (reportID == HID.ReportID.stylus || reportID == HID.ReportID.stylusVendor)
        let isStylusTouchReport = (reportID == HID.ReportID.stylusTouch)
        guard isNativePenReport || isStylusTouchReport else {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if isNativePenReport {
            lastNativeStylusReportTime = now
        } else if isStylusTouchReport && (now - lastNativeStylusReportTime) < 0.40 {
            // Deduplicate interface 1 `0x20` packet when full 18-byte `0x06`/`0x0B` stylus stream is active.
            return
        }

        var bytes = Array(UnsafeBufferPointer(start: reportPtr, count: length))
        if bytes.first != reportID {
            bytes.insert(reportID, at: 0)
        }

        if case let .stylus(sample) = reportParser.parse(bytes: bytes, timestamp: now) {
            hasReceivedRawStylusReport = true
            pendingRawStylusSample = sample
            lastStylusPacketTime = now
            if sample.inRange || sample.isTipTouching || sample.barrelSwitch || sample.isTopButtonActive {
                lastTouchOrStylusActivityTime = now
            }
            syncTapState()
            scheduleStylusTapCooldownCheck()
            if config.debugMode {
                log("HID-RAW stylus report=0x\(String(format: "%02X", reportID)) tip=\(sample.tipSwitch) inRange=\(sample.inRange) eraser=\(sample.eraser) barrel=\(sample.barrelSwitch) top=\(sample.secondaryBarrelSwitch) x=\(Int(sample.rawX)) y=\(Int(sample.rawY)) p=\(String(format: "%.2f", sample.pressure))")
            }
            scheduleFrameFlush()
        }
    }

    /// Returns `true` when `page` carries stylus switch flags (`0x000D` Digitizer or `0xFF11` Wacom Vendor).
    public static func isStylusSwitchPage(_ page: UInt32) -> Bool {
        page == HID.Page.digitizer.rawValue || page == HID.Page.wacomVendor.rawValue
    }

    // MARK: - Calibration Resolution

    private func resolveCalibration() {
        var resolved = CalibrationData.m14tFactory

        if let saved = CalibrationStore.load(), !config.hasManualCalibration, !config.autoCalibrate {
            resolved = saved
            observed.seed(with: saved)
            log("💾 Loaded custom calibration: \(describe(resolved))")
        }

        if let v = config.manualXMin { resolved.xMin = v }
        if let v = config.manualXMax { resolved.xMax = v }
        if let v = config.manualYMin { resolved.yMin = v }
        if let v = config.manualYMax { resolved.yMax = v }

        calibration = resolved
        mapper.calibration = resolved

        if config.autoCalibrate {
            log("🎯 Auto-calibrate ON — touch all four corners of the M14t screen")
        }
    }

    // MARK: - Frame-Coalesced Input Value Handling

    private func handleInputValue(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let reportID = IOHIDElementGetReportID(element)

        // Ignore legacy Mouse Emulation collection (ReportID 1, 0..32767)
        if reportID == UInt32(HID.ReportID.mouseFallback) {
            return
        }

        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let intVal = IOHIDValueGetIntegerValue(value)
        let logicalMax = Double(IOHIDElementGetLogicalMax(element))

        if config.debugMode {
            log("HID  report=\(reportID) page=0x\(hex(Int(page))) usage=0x\(hex(Int(usage))) val=\(intVal) max=\(Int(logicalMax))")
        }

        let parent = IOHIDElementGetParent(element)
        let parentUsage = parent.map { IOHIDElementGetUsage($0) } ?? 0
        let isPrimaryFingerTouch = (reportID == UInt32(HID.ReportID.multiTouch))
        let isStylusElement = !isPrimaryFingerTouch && (
            reportID == UInt32(HID.ReportID.stylus) ||
            reportID == UInt32(HID.ReportID.stylusVendor) ||
            reportID == UInt32(HID.ReportID.stylusTouch) ||
            parentUsage == HID.Digitizer.stylus.rawValue
        )

        if isStylusElement {
            // `IOHIDManagerRegisterInputReportCallback` decodes complete atomic 0x06/0x0B/0x20 packets;
            // keep element-level decoding only as a fallback if raw reports have not arrived.
            guard !hasReceivedRawStylusReport else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if reportID == UInt32(HID.ReportID.stylus) || reportID == UInt32(HID.ReportID.stylusVendor) {
                lastNativeStylusReportTime = now
            } else if reportID == UInt32(HID.ReportID.stylusTouch) {
                guard (now - lastNativeStylusReportTime) >= 0.40 else { return }
                if Self.isStylusSwitchPage(page) && usage == HID.Digitizer.tipSwitch.rawValue {
                    let touching = (intVal != 0)
                    stylusState.tipSwitch = touching
                    stylusState.inRange = touching
                    stylusState.rawPressure = touching ? stylusState.maxPressure * 0.65 : 0
                    stylusState.dirty = true
                    lastStylusPacketTime = now
                    syncTapState()
                    scheduleFrameFlush()
                    return
                }
            }
            updateStylusElement(page: page, usage: usage, intVal: intVal, logicalMax: logicalMax)
            lastStylusPacketTime = now
            syncTapState()
            scheduleFrameFlush()
            return
        }

        let device = IOHIDElementGetDevice(element)
        let devPtr = Unmanaged.passUnretained(device).toOpaque()
        let parentCookie = parent.map { IOHIDElementGetCookie($0) } ?? IOHIDElementGetCookie(element)
        let key = FingerSlotKey(device: devPtr, reportID: reportID, collectionCookie: parentCookie)

        var slot = fingerSlots[key] ?? FingerSlotState(slotID: Int(parentCookie))

        switch (page, usage) {
        case (HID.Page.digitizer.rawValue, HID.Digitizer.tipSwitch.rawValue):
            let touching = (intVal != 0)
            slot.tipSwitch = touching
            if !touching {
                slot.isConfident = true
                slot.hasX = false
                slot.hasY = false
            }
            fingerSlots[key] = slot
            scheduleFrameFlush()

        case (HID.Page.digitizer.rawValue, HID.Digitizer.confidence.rawValue):
            slot.isConfident = (intVal != 0)
            fingerSlots[key] = slot
            scheduleFrameFlush()

        case (HID.Page.genericDesktop.rawValue, HID.GenericDesktop.x.rawValue):
            slot.rawX = Double(intVal)
            slot.hasX = true
            if logicalMax > 100 { slot.maxX = logicalMax }
            fingerSlots[key] = slot
            if slot.tipSwitch {
                recordForAutoCalibration(x: Double(intVal))
            }
            scheduleFrameFlush()

        case (HID.Page.genericDesktop.rawValue, HID.GenericDesktop.y.rawValue):
            slot.rawY = Double(intVal)
            slot.hasY = true
            if logicalMax > 100 { slot.maxY = logicalMax }
            fingerSlots[key] = slot
            if slot.tipSwitch {
                recordForAutoCalibration(y: Double(intVal))
            }
            scheduleFrameFlush()

        default:
            break
        }
    }

    private func updateStylusElement(page: UInt32, usage: UInt32, intVal: CFIndex, logicalMax: Double) {
        if Self.isStylusSwitchPage(page) {
            switch usage {
            case HID.Digitizer.tipSwitch.rawValue:
                stylusState.tipSwitch = (intVal != 0)
                stylusState.dirty = true
                return
            case HID.Digitizer.barrelSwitch.rawValue:
                stylusState.barrelSwitch = (intVal != 0)
                stylusState.dirty = true
                return
            case HID.Digitizer.secondaryBarrelSwitch.rawValue:
                stylusState.secondaryBarrelSwitch = (intVal != 0)
                stylusState.dirty = true
                return
            case HID.Digitizer.eraser.rawValue:
                stylusState.eraser = (intVal != 0)
                stylusState.dirty = true
                return
            case HID.Digitizer.invert.rawValue:
                stylusState.invert = (intVal != 0)
                stylusState.dirty = true
                return
            case HID.Digitizer.inRange.rawValue:
                stylusState.inRange = (intVal != 0)
                stylusState.dirty = true
                return
            default:
                break
            }
        }

        switch (page, usage) {
        case (HID.Page.digitizer.rawValue, HID.Digitizer.tipPressure.rawValue):
            stylusState.rawPressure = Double(intVal)
            if logicalMax > 0 { stylusState.maxPressure = logicalMax }
            stylusState.dirty = true
        case (HID.Page.digitizer.rawValue, HID.Digitizer.xTilt.rawValue):
            let scale = logicalMax > 0 ? logicalMax : 90.0
            let signedDeg = (intVal > 127 && intVal <= 255) ? Double(Int8(bitPattern: UInt8(intVal))) : Double(intVal)
            stylusState.tiltX = min(max(signedDeg / scale, -1.0), 1.0)
            stylusState.dirty = true
        case (HID.Page.digitizer.rawValue, HID.Digitizer.yTilt.rawValue):
            let scale = logicalMax > 0 ? logicalMax : 90.0
            let signedDeg = (intVal > 127 && intVal <= 255) ? Double(Int8(bitPattern: UInt8(intVal))) : Double(intVal)
            stylusState.tiltY = min(max(signedDeg / scale, -1.0), 1.0)
            stylusState.dirty = true
        case (HID.Page.genericDesktop.rawValue, HID.GenericDesktop.x.rawValue):
            stylusState.rawX = Double(intVal)
            if logicalMax > 100 { stylusState.maxX = logicalMax }
            stylusState.dirty = true
        case (HID.Page.genericDesktop.rawValue, HID.GenericDesktop.y.rawValue):
            stylusState.rawY = Double(intVal)
            if logicalMax > 100 { stylusState.maxY = logicalMax }
            stylusState.dirty = true
        default:
            break
        }
    }

    private func scheduleFrameFlush() {
        guard !frameFlushScheduled else { return }
        frameFlushScheduled = true

        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self else { return }
            self.frameFlushScheduled = false
            self.flushCoalescedFrame()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func flushCoalescedFrame() {
        let now = ProcessInfo.processInfo.systemUptime

        // Pause touch/stylus emission while the target display is absent so input never redirects to another monitor.
        guard currentDisplay != nil else {
            pendingRawStylusSample = nil
            stylusState.dirty = false
            return
        }

        // 1. Flush Smart Pencil / Active Stylus if active
        if let rawSample = pendingRawStylusSample {
            pendingRawStylusSample = nil
            stylusState.dirty = false
            flushStylusSample(rawSample)
            if gestureEngine.isStylusInRange && config.palmRejectionWhileStylusInRange {
                clearActiveFingerSlots()
                return
            }
            if rawSample.inRange || rawSample.isTipTouching {
                return
            }
        } else if stylusState.dirty {
            stylusState.dirty = false
            let u = stylusState.maxX > 0 ? stylusState.rawX / stylusState.maxX : 0
            let v = stylusState.maxY > 0 ? stylusState.rawY / stylusState.maxY : 0
            let p = stylusState.maxPressure > 0 ? stylusState.rawPressure / stylusState.maxPressure : 0.5
            let sample = StylusSample(
                tipSwitch: stylusState.tipSwitch,
                barrelSwitch: stylusState.barrelSwitch,
                secondaryBarrelSwitch: stylusState.secondaryBarrelSwitch,
                eraser: stylusState.eraser,
                invert: stylusState.invert,
                inRange: stylusState.inRange,
                rawX: stylusState.rawX,
                rawY: stylusState.rawY,
                pressure: p,
                tiltX: stylusState.tiltX,
                tiltY: stylusState.tiltY,
                timestamp: now
            )
            let screenPt = mapper.mapNormalized(u: u, v: v)
            flushStylusSample(sample, overrideScreenPoint: screenPt)
            if gestureEngine.isStylusInRange && config.palmRejectionWhileStylusInRange {
                clearActiveFingerSlots()
                return
            }
            if sample.inRange || sample.isTipTouching {
                return
            }
        }

        // If Smart Pencil is currently hovering/writing and palm rejection is enabled, drop resting palm/finger slots.
        if config.stylusEnabled && config.palmRejectionWhileStylusInRange && gestureEngine.isStylusInRange {
            let timeoutActions = gestureEngine.checkTimeouts(now: now)
            if !timeoutActions.isEmpty {
                emitter.execute(timeoutActions)
            }
            if gestureEngine.isStylusInRange {
                clearActiveFingerSlots()
                return
            }
        }

        // 2. Collect all active finger slots (keyed by their distinct Finger collection cookie 2..6)
        let useCustomCalibration = config.autoCalibrate || config.hasManualCalibration || CalibrationStore.load() != nil
        var activeMapped: [MappedContact] = []

        let sortedSlots = fingerSlots.sorted { $0.key.collectionCookie < $1.key.collectionCookie }
        for (_, slot) in sortedSlots where slot.tipSwitch && slot.isConfident && (slot.hasX || slot.hasY || slot.rawX > 0 || slot.rawY > 0) {
            let screenPt: CGPoint
            if useCustomCalibration && abs(slot.maxX - HID.Hardware.touchMaxX) < 100 {
                screenPt = mapper.map(rawX: slot.rawX, rawY: slot.rawY)
            } else {
                let u = slot.maxX > 0 ? slot.rawX / slot.maxX : 0
                let v = slot.maxY > 0 ? slot.rawY / slot.maxY : 0
                screenPt = mapper.mapNormalized(u: u, v: v)
            }
            activeMapped.append(MappedContact(id: slot.slotID, point: screenPt))
        }

        guard !activeMapped.isEmpty || previousActiveFingerCount > 0 else {
            if !gestureEngine.isStylusInRange {
                isTouchActive = false
                stopHoldWatchdog()
                syncTapState()
            }
            return
        }
        previousActiveFingerCount = activeMapped.count
        isTouchActive = !activeMapped.isEmpty || gestureEngine.isStylusInRange
        if !activeMapped.isEmpty {
            lastTouchOrStylusActivityTime = now
            recordTouchMovedCursorToExternal()
        }
        syncTapState()
        if isTouchActive {
            ensureHoldWatchdogRunning()
        } else {
            stopHoldWatchdog()
        }

        let actions = gestureEngine.processFrame(contacts: activeMapped, timestamp: now)
        if Self.shouldLogGestureActions(actions, debugMode: config.debugMode) {
            log("🖐️  fingers=\(activeMapped.count) → \(actions)")
        }
        emitter.execute(actions)
    }

    private func flushStylusSample(_ sample: StylusSample, overrideScreenPoint: CGPoint? = nil) {
        let screenPt = overrideScreenPoint ?? mapper.mapNormalized(u: sample.normalizedX, v: sample.normalizedY)
        let stylusActive = sample.inRange || sample.isTipTouching || sample.barrelSwitch || sample.isTopButtonActive
        if stylusActive {
            lastTouchOrStylusActivityTime = sample.timestamp
            recordTouchMovedCursorToExternal()
        }
        let actions = gestureEngine.processStylus(sample: sample, screenPoint: screenPt)
        isTouchActive = gestureEngine.isStylusInRange || previousActiveFingerCount > 0
        syncTapState()
        scheduleStylusTapCooldownCheck()
        if isTouchActive {
            ensureHoldWatchdogRunning()
        } else {
            stopHoldWatchdog()
        }
        if !actions.isEmpty {
            if Self.shouldLogGestureActions(actions, debugMode: config.debugMode) {
                log("✏️  stylus → \(actions)")
            }
            emitter.execute(actions)
        }
    }

    private func clearActiveFingerSlots() {
        for key in fingerSlots.keys {
            fingerSlots[key]?.tipSwitch = false
            fingerSlots[key]?.isConfident = true
            fingerSlots[key]?.hasX = false
            fingerSlots[key]?.hasY = false
        }
        previousActiveFingerCount = 0
    }

    // MARK: - On-Demand Hold Watchdog Timer

    private func ensureHoldWatchdogRunning() {
        guard isRunning, holdTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(40), repeating: .milliseconds(40))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.isTouchActive || self.gestureEngine.isStylusInRange else {
                self.stopHoldWatchdog()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let actions = self.gestureEngine.checkTimeouts(now: now)
            if !actions.isEmpty {
                if Self.shouldLogGestureActions(actions, debugMode: self.config.debugMode) {
                    self.log("⏱️  hold → \(actions)")
                }
                self.emitter.execute(actions)
            }
            if !self.gestureEngine.isStylusInRange && self.previousActiveFingerCount == 0 {
                self.isTouchActive = false
                self.stopHoldWatchdog()
                self.scheduleStylusTapCooldownCheck()
            }
            self.syncTapState()
        }
        self.holdTimer = timer
        timer.resume()
    }

    private func stopHoldWatchdog() {
        holdTimer?.cancel()
        holdTimer = nil
    }

    // MARK: - Cursor Auto-Return to Main Display

    public func updateConfig(_ newConfig: TouchConfig) {
        let oldConfig = self.config
        self.config = newConfig
        self.gestureEngine.config = newConfig
        self.mapper.invertX = newConfig.invertX
        self.mapper.invertY = newConfig.invertY

        if oldConfig.displayResolutionPreset != newConfig.displayResolutionPreset {
            hasAppliedResolutionPreset = false
        }
        if oldConfig.displayIndex != newConfig.displayIndex ||
            oldConfig.displayUUID != newConfig.displayUUID ||
            oldConfig.autoDetectM14tDisplay != newConfig.autoDetectM14tDisplay ||
            oldConfig.displayResolutionPreset != newConfig.displayResolutionPreset {
            pinnedDisplayUUID = newConfig.displayUUID
            refreshTargetDisplay(logUpdate: true)
        }

        if oldConfig.autoCalibrate != newConfig.autoCalibrate ||
            oldConfig.manualXMin != newConfig.manualXMin ||
            oldConfig.manualXMax != newConfig.manualXMax ||
            oldConfig.manualYMin != newConfig.manualYMin ||
            oldConfig.manualYMax != newConfig.manualYMax {
            resolveCalibration()
        }

        syncTapState()
        if newConfig.returnCursorToMainDisplay || newConfig.stylusEnabled {
            setupCursorAutoReturnTap()
        } else {
            tearDownCursorAutoReturnTap()
        }

        updateDaemonState(trustedAX: isAccessibilityTrusted, trustedIM: isInputMonitoringTrusted)
    }

    public func setAutoCalibrate(_ enabled: Bool) {
        config.autoCalibrate = enabled
        if enabled {
            observed = ObservedRange()
            log("🎯 Auto-calibrate ON — touch all four corners of the M14t screen")
        } else {
            resolveCalibration()
            log("✅ Auto-calibrate OFF")
        }
    }

    public static func shouldLogGestureActions(_ actions: [GestureAction], debugMode: Bool) -> Bool {
        debugMode && !actions.isEmpty
    }

    /// Passive tablet-only mask (`tabletPointer | tabletProximity`).
    /// Physical mice and trackpads emit 0 tablet events/hour, so keeping this tiny mask
    /// enabled costs 0.0% CPU while catching the very first Wacom proximity packet.
    public static func passiveTabletTapEventMask(stylusEnabled: Bool) -> CGEventMask {
        guard stylusEnabled else { return 0 }
        return (1 << CGEventType.tabletPointer.rawValue) |
               (1 << CGEventType.tabletProximity.rawValue)
    }

    /// High-frequency pointer/scroll mask (`mouseMoved`, buttons, drags, optional `scrollWheel`).
    /// Created disabled and enabled ONLY while Smart Pencil is active or cursor auto-return is armed.
    public static func onDemandPointerTapEventMask(
        stylusEnabled: Bool,
        returnCursorToMainDisplay: Bool
    ) -> CGEventMask {
        guard stylusEnabled || returnCursorToMainDisplay else { return 0 }
        var mask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue)
        if returnCursorToMainDisplay {
            mask |= (1 << CGEventType.scrollWheel.rawValue)
        }
        return mask
    }

    public static func globalTapEventMask(
        stylusEnabled: Bool,
        returnCursorToMainDisplay: Bool
    ) -> CGEventMask {
        passiveTabletTapEventMask(stylusEnabled: stylusEnabled) |
        onDemandPointerTapEventMask(
            stylusEnabled: stylusEnabled,
            returnCursorToMainDisplay: returnCursorToMainDisplay
        )
    }

    public static func shouldEnablePointerTap(
        stylusEnabled: Bool,
        returnCursorToMainDisplay: Bool,
        isStylusInRange: Bool,
        timeSinceLastStylusPacket: TimeInterval,
        cursorMovedByTouchToExternal: Bool
    ) -> Bool {
        let needsStylusSuppression = stylusEnabled && (
            isStylusInRange || (timeSinceLastStylusPacket >= 0 && timeSinceLastStylusPacket < 0.30)
        )
        let needsCursorAutoReturn = returnCursorToMainDisplay && cursorMovedByTouchToExternal
        return needsStylusSuppression || needsCursorAutoReturn
    }

    private func refreshPointerTapEnablement(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        var tapToToggle: CFMachPort?
        var nextEnabled = false
        withTapLock {
            let shouldEnable = Self.shouldEnablePointerTap(
                stylusEnabled: tapState.stylusEnabled,
                returnCursorToMainDisplay: tapState.returnCursorToMainDisplay,
                isStylusInRange: tapState.isStylusInRange,
                timeSinceLastStylusPacket: now - tapState.lastStylusPacketTime,
                cursorMovedByTouchToExternal: tapState.cursorMovedByTouchToExternal
            )
            if tapState.isPointerTapEnabled != shouldEnable, let tap = pointerEventTap {
                tapState.isPointerTapEnabled = shouldEnable
                tapToToggle = tap
                nextEnabled = shouldEnable
            }
        }
        if let tap = tapToToggle {
            CGEvent.tapEnable(tap: tap, enable: nextEnabled)
        }
    }

    private func scheduleStylusTapCooldownCheck() {
        stylusTapCooldownWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.refreshPointerTapEnablement()
        }
        stylusTapCooldownWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: item)
    }

    private func setupCursorAutoReturnTap() {
        let tabletMask = Self.passiveTabletTapEventMask(stylusEnabled: config.stylusEnabled)
        let pointerMask = Self.onDemandPointerTapEventMask(
            stylusEnabled: config.stylusEnabled,
            returnCursorToMainDisplay: config.returnCursorToMainDisplay
        )
        guard tabletMask != 0 || pointerMask != 0 else {
            tearDownCursorAutoReturnTap()
            return
        }
        guard isAccessibilityTrusted else { return }
        if eventTapThread != nil,
           activeTabletTapMask == tabletMask,
           activePointerTapMask == pointerMask {
            refreshPointerTapEnablement()
            return
        }

        tearDownCursorAutoReturnTap()

        let context = Unmanaged.passUnretained(self).toOpaque()

        var createdTabletTap: CFMachPort?
        var createdTabletSource: CFRunLoopSource?
        if tabletMask != 0 {
            guard let tTap = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: tabletMask,
                callback: { (proxy, type, event, refcon) -> Unmanaged<CGEvent>? in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let driver = Unmanaged<HIDTouchDriver>.fromOpaque(refcon).takeUnretainedValue()
                    return driver.handlePassiveTabletEvent(proxy: proxy, type: type, event: event)
                },
                userInfo: context
            ),
            let tSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tTap, 0) else {
                log("⚠️  Could not create tablet proximity event tap (check Accessibility permission)")
                return
            }
            createdTabletTap = tTap
            createdTabletSource = tSource
        }

        var createdPointerTap: CFMachPort?
        var createdPointerSource: CFRunLoopSource?
        if pointerMask != 0 {
            guard let pTap = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: pointerMask,
                callback: { (proxy, type, event, refcon) -> Unmanaged<CGEvent>? in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let driver = Unmanaged<HIDTouchDriver>.fromOpaque(refcon).takeUnretainedValue()
                    return driver.handleOnDemandPointerEvent(proxy: proxy, type: type, event: event)
                },
                userInfo: context
            ),
            let pSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, pTap, 0) else {
                if let tTap = createdTabletTap {
                    CFMachPortInvalidate(tTap)
                }
                log("⚠️  Could not create on-demand pointer event tap (check Accessibility permission)")
                return
            }
            // Start disabled so normal 1,000 Hz physical mouse/trackpad movements incur 0% CPU.
            CGEvent.tapEnable(tap: pTap, enable: false)
            createdPointerTap = pTap
            createdPointerSource = pSource
        }

        withTapLock {
            self.tabletEventTap = createdTabletTap
            self.tabletEventTapSource = createdTabletSource
            self.pointerEventTap = createdPointerTap
            self.pointerEventTapSource = createdPointerSource
            self.activeTabletTapMask = tabletMask
            self.activePointerTapMask = pointerMask
            self.tapState.isPointerTapEnabled = false
        }

        let ready = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        self.eventTapDoneSemaphore = done

        let thread = Thread { [weak self] in
            let rl = CFRunLoopGetCurrent()
            if let self {
                self.withTapLock {
                    self.eventTapRunLoop = rl
                }
            }
            if let createdTabletSource, let createdTabletTap {
                CFRunLoopAddSource(rl, createdTabletSource, .commonModes)
                CGEvent.tapEnable(tap: createdTabletTap, enable: true)
            }
            if let createdPointerSource {
                CFRunLoopAddSource(rl, createdPointerSource, .commonModes)
            }
            ready.signal()
            CFRunLoopRun()
            if let createdTabletSource {
                CFRunLoopRemoveSource(rl, createdTabletSource, .commonModes)
            }
            if let createdPointerSource {
                CFRunLoopRemoveSource(rl, createdPointerSource, .commonModes)
            }
            done.signal()
        }
        thread.name = "com.talesfonseca.M14tTouch.EventTap"
        thread.qualityOfService = .userInteractive
        self.eventTapThread = thread
        thread.start()
        ready.wait()

        syncTapState()
        log("🔄 Native tablet filter & on-demand pointer tap ready")
    }

    private func tearDownCursorAutoReturnTap() {
        stylusTapCooldownWorkItem?.cancel()
        stylusTapCooldownWorkItem = nil

        let doneSem = eventTapDoneSemaphore
        var tTapToClose: CFMachPort?
        var pTapToClose: CFMachPort?
        var rlToStop: CFRunLoop?

        withTapLock {
            tTapToClose = tabletEventTap
            pTapToClose = pointerEventTap
            rlToStop = eventTapRunLoop
            tabletEventTap = nil
            tabletEventTapSource = nil
            pointerEventTap = nil
            pointerEventTapSource = nil
            eventTapRunLoop = nil
            activeTabletTapMask = 0
            activePointerTapMask = 0
            tapState.isPointerTapEnabled = false
            tapState.cursorMovedByTouchToExternal = false
            tapState.lastMainDisplayPosition = nil
        }

        if let tap = tTapToClose {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let tap = pTapToClose {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl = rlToStop {
            CFRunLoopStop(rl)
            CFRunLoopWakeUp(rl)
        }
        if let doneSem {
            _ = doneSem.wait(timeout: .now() + .milliseconds(250))
        }

        eventTapDoneSemaphore = nil
        eventTapThread = nil
        cursorMovedByTouchToExternal = false
        lastMainDisplayPosition = nil
    }

    private func handlePassiveTabletEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let tTap = withTapLock { tabletEventTap }
            if let tTap {
                CGEvent.tapEnable(tap: tTap, enable: true)
            }
            DispatchQueue.main.async { [weak self] in
                self?.recheckPermissions()
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == MouseEmitter.syntheticEventUserData {
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        let vid = Int(event.getIntegerValueField(.tabletProximityEventVendorID))
        let shouldSuppress = withTapLock { () -> Bool in
            guard tapState.stylusEnabled else { return false }
            let recentlyActive = tapState.isStylusInRange || (now - tapState.lastStylusPacketTime) < 0.30
            if vid == 0 || HID.Hardware.wacomVendorIDs.contains(vid) || recentlyActive {
                tapState.lastStylusPacketTime = now
                return true
            }
            return false
        }

        if shouldSuppress {
            // Arm pointer tap immediately so any trailing AppleUserHIDEventDriver mouse packets are suppressed too.
            refreshPointerTapEnablement(now: now)
            DispatchQueue.main.async { [weak self] in
                self?.scheduleStylusTapCooldownCheck()
            }
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleOnDemandPointerEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            withTapLock {
                tapState.isPointerTapEnabled = false
            }
            refreshPointerTapEnablement()
            DispatchQueue.main.async { [weak self] in
                self?.recheckPermissions()
            }
            return Unmanaged.passUnretained(event)
        }

        // Always pass synthetic events generated by our own M14t driver untouched.
        if event.getIntegerValueField(.eventSourceUserData) == MouseEmitter.syntheticEventUserData {
            return Unmanaged.passUnretained(event)
        }

        let snapshot: GlobalTapState = withTapLock { tapState }
        let now = ProcessInfo.processInfo.systemUptime
        let timeSinceStylus = now - snapshot.lastStylusPacketTime

        // Self-disarm immediately if neither Smart Pencil suppression nor cursor auto-return is active.
        if !Self.shouldEnablePointerTap(
            stylusEnabled: snapshot.stylusEnabled,
            returnCursorToMainDisplay: snapshot.returnCursorToMainDisplay,
            isStylusInRange: snapshot.isStylusInRange,
            timeSinceLastStylusPacket: timeSinceStylus,
            cursorMovedByTouchToExternal: snapshot.cursorMovedByTouchToExternal
        ) {
            refreshPointerTapEnablement(now: now)
            return Unmanaged.passUnretained(event)
        }

        let stylusRecentlyActive = snapshot.stylusEnabled && (
            snapshot.isStylusInRange || (timeSinceStylus >= 0 && timeSinceStylus < 0.30)
        )
        let mouseSubtype = event.getIntegerValueField(.mouseEventSubtype)
        let isNativeTabletMouse = (mouseSubtype == 1 || mouseSubtype == 2)

        // Suppress macOS's built-in AppleUserHIDEventDriver events from the M14t Wacom digitizer,
        // which otherwise jump the cursor to the Main Display (0,0) and fight our M14t mapping.
        if snapshot.stylusEnabled && (isNativeTabletMouse || (stylusRecentlyActive && type != .scrollWheel)) {
            if isNativeTabletMouse {
                let vid = Int(event.getIntegerValueField(.tabletProximityEventVendorID))
                if vid == 0 || HID.Hardware.wacomVendorIDs.contains(vid) || stylusRecentlyActive {
                    return nil
                }
            } else if stylusRecentlyActive {
                return nil
            }
        }

        guard snapshot.returnCursorToMainDisplay, snapshot.cursorMovedByTouchToExternal else {
            return Unmanaged.passUnretained(event)
        }

        // Only consider mouse-down / move / drag / scroll for cursor auto-return (ignore trailing mouse-up).
        switch type {
        case .leftMouseUp, .rightMouseUp, .otherMouseUp, .tabletPointer, .tabletProximity:
            return Unmanaged.passUnretained(event)
        default:
            break
        }

        // If touch or stylus is currently active (or just finished within 350ms), never warp back prematurely.
        guard !snapshot.isTouchActive,
              !snapshot.isStylusInRange,
              (now - snapshot.lastTouchOrStylusActivityTime) >= 0.35 else {
            return Unmanaged.passUnretained(event)
        }

        let mainBounds = snapshot.mainDisplayBounds.isEmpty
            ? CGDisplayBounds(CGMainDisplayID())
            : snapshot.mainDisplayBounds

        var savedMainPos: CGPoint?
        var shouldWarp = false
        withTapLock {
            if tapState.cursorMovedByTouchToExternal {
                tapState.cursorMovedByTouchToExternal = false
                savedMainPos = tapState.lastMainDisplayPosition
                tapState.lastMainDisplayPosition = nil
                shouldWarp = true
            }
        }
        guard shouldWarp else {
            return Unmanaged.passUnretained(event)
        }

        // Disarm pointer tap immediately now that cursor auto-return has fired!
        refreshPointerTapEnablement(now: now)

        DispatchQueue.main.async { [weak self] in
            self?.cursorMovedByTouchToExternal = false
            self?.lastMainDisplayPosition = nil
        }

        // If pointer is already on main display, reset flag without jumping
        if mainBounds.contains(event.location) {
            return Unmanaged.passUnretained(event)
        }

        let targetPoint: CGPoint
        if let saved = savedMainPos, mainBounds.contains(saved) {
            targetPoint = saved
        } else {
            targetPoint = CGPoint(x: mainBounds.midX, y: mainBounds.midY)
        }

        if snapshot.debugMode {
            DispatchQueue.main.async { [weak self] in
                self?.log("🎯 Auto-returning pointer to main display: \(targetPoint)")
            }
        }

        CGWarpMouseCursorPosition(targetPoint)
        event.location = targetPoint

        return Unmanaged.passUnretained(event)
    }

    private func recordTouchMovedCursorToExternal() {
        guard config.returnCursorToMainDisplay else { return }
        guard let current = currentDisplay, !current.isMain else { return }

        let alreadyMoved = withTapLock { tapState.cursorMovedByTouchToExternal }
        if !alreadyMoved {
            let mainBounds = CGDisplayBounds(CGMainDisplayID())
            var savedPos: CGPoint?
            if let currentPos = currentCursorPosition(), mainBounds.contains(currentPos) {
                savedPos = currentPos
            }
            withTapLock {
                tapState.mainDisplayBounds = mainBounds
                if let savedPos {
                    tapState.lastMainDisplayPosition = savedPos
                }
                tapState.cursorMovedByTouchToExternal = true
            }
            cursorMovedByTouchToExternal = true
            lastMainDisplayPosition = savedPos
            refreshPointerTapEnablement()
        }
    }

    private func currentCursorPosition() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    // MARK: - Auto-calibration

    private func recordForAutoCalibration(x: Double? = nil, y: Double? = nil) {
        guard config.autoCalibrate else { return }
        if observed.update(x: x, y: y), let snapshot = observed.snapshot() {
            calibration = snapshot
            mapper.calibration = snapshot
            CalibrationStore.save(snapshot)
            log("🎯 Auto-cal: \(describe(snapshot))")
        }
    }

    private func describe(_ c: CalibrationData) -> String {
        "X \(Int(c.xMin))–\(Int(c.xMax))  Y \(Int(c.yMin))–\(Int(c.yMax))"
    }

    private func hex(_ value: Int) -> String { String(format: "%04X", value) }

    private func log(_ message: String) {
        if let onLog {
            guard config.debugMode else { return }
            onLog(message)
        } else {
            print(message)
            fflush(stdout)
        }
    }
}

// MARK: - Observed Range

struct ObservedRange {
    private var minX = Double.infinity
    private var maxX = -Double.infinity
    private var minY = Double.infinity
    private var maxY = -Double.infinity

    mutating func seed(with c: CalibrationData) {
        minX = c.xMin; maxX = c.xMax
        minY = c.yMin; maxY = c.yMax
    }

    mutating func update(x: Double?, y: Double?) -> Bool {
        var changed = false
        if let x, x >= 0 {
            if x < minX { minX = x; changed = true }
            if x > maxX { maxX = x; changed = true }
        }
        if let y, y >= 0 {
            if y < minY { minY = y; changed = true }
            if y > maxY { maxY = y; changed = true }
        }
        return changed
    }

    func snapshot() -> CalibrationData? {
        guard minX < maxX, minY < maxY else { return nil }
        return CalibrationData(xMin: minX, xMax: maxX, yMin: minY, yMax: maxY)
    }
}
