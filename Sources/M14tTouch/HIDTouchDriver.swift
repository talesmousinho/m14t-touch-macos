import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.hid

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
    private var rawReportBuffers: [UnsafeMutableRawPointer: UnsafeMutablePointer<UInt8>] = [:]
    private let rawReportBufferSize = 64
    private var lastStylusPacketTime: TimeInterval = -100
    private var lastTouchOrStylusActivityTime: TimeInterval = -100
    private var hasSeenPrimaryReport0x0C = false
    private var frameFlushScheduled = false
    private var previousActiveFingerCount = 0
    private var isTouchActive = false
    private var hasAppliedResolutionPreset = false

    // Display & Coordinate mapping state
    private var calibration: CalibrationData = .m14tFactory
    private var mapper: CoordinateMapper
    private var displayObserver: DisplayReconfigurationObserver?
    private var currentDisplay: DisplayInfo?
    private var observed = ObservedRange()

    // Cursor Auto-Return to Main Display state
    private var cursorMovedByTouchToExternal = false
    private var lastMainDisplayPosition: CGPoint?
    private var eventTap: CFMachPort?
    private var eventTapRunLoopSource: CFRunLoopSource?

    // Timers for stationary long-press right-click and Accessibility/Input Monitoring permission polling
    private var holdTimer: DispatchSourceTimer?
    private var permissionTimer: DispatchSourceTimer?
    private var isAccessibilityTrusted = false
    private var isInputMonitoringTrusted = false
    private var isHidOpen = false

    public private(set) var isRunning = false
    public var onPermissionStateChanged: ((_ accessibility: Bool, _ inputMonitoring: Bool) -> Void)?
    public var onLog: ((String) -> Void)?

    public var isAccessibilityPermissionGranted: Bool { isAccessibilityTrusted }
    public var isInputMonitoringPermissionGranted: Bool { isInputMonitoringTrusted && isHidOpen }

    public init(config: TouchConfig) {
        self.config = config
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
        startHoldWatchdog()
        setupCursorAutoReturnTap()
    }

    private func openHIDManager() {
        if let existing = self.manager {
            IOHIDManagerUnscheduleFromRunLoop(existing, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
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

        IOHIDManagerRegisterInputValueCallback(manager, { ctx, _, _, value in
            HIDTouchDriver.from(ctx).handleInputValue(value)
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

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
        tearDownCursorAutoReturnTap()
        holdTimer?.cancel()
        holdTimer = nil
        permissionTimer?.cancel()
        permissionTimer = nil
        displayObserver?.stop()
        displayObserver = nil

        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            self.manager = nil
        }
        for (_, buf) in rawReportBuffers {
            buf.deallocate()
        }
        rawReportBuffers.removeAll()
        pendingRawStylusSample = nil
        isHidOpen = false
        isRunning = false
        fingerSlots.removeAll()
    }

    private static func from(_ ctx: UnsafeMutableRawPointer?) -> HIDTouchDriver {
        Unmanaged<HIDTouchDriver>.fromOpaque(ctx!).takeUnretainedValue()
    }

    // MARK: - Accessibility & Input Monitoring Permission Monitor

    private func updateDaemonState() {
        let trustedAX = AXIsProcessTrusted()
        let trustedIM = (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted) && isHidOpen
        let binaryPath = CommandLine.arguments.first ?? "m14ttouch"
        let state = DaemonState(
            pid: Int(ProcessInfo.processInfo.processIdentifier),
            isAccessibilityTrusted: trustedAX,
            isInputMonitoringTrusted: trustedIM,
            binaryPath: binaryPath,
            activeConfig: config
        )
        DaemonStateStore.save(state)
        onPermissionStateChanged?(trustedAX, trustedIM)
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

        updateDaemonState()
    }

    private func startPermissionMonitor() {
        isAccessibilityTrusted = AXIsProcessTrusted()
        isInputMonitoringTrusted = (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)
        updateDaemonState()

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

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let trustedAXNow = AXIsProcessTrusted()
            let trustedIMNow = (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)

            if trustedIMNow && (!self.isInputMonitoringTrusted || !self.isHidOpen) {
                self.isInputMonitoringTrusted = true
                self.log("✅ Input Monitoring permission granted — opening M14t HID digitizer!")
                self.openHIDManager()
            } else if !trustedIMNow && self.isInputMonitoringTrusted {
                self.isInputMonitoringTrusted = false
                self.updateDaemonState()
            }

            if trustedAXNow && !self.isAccessibilityTrusted {
                self.isAccessibilityTrusted = true
                self.updateDaemonState()
                self.log("✅ Accessibility permission granted — pointer & trackpad gestures active!")
                self.setupCursorAutoReturnTap()
            } else if !trustedAXNow && self.isAccessibilityTrusted {
                self.isAccessibilityTrusted = false
                self.updateDaemonState()
                self.tearDownCursorAutoReturnTap()
            }
        }
        self.permissionTimer = timer
        timer.resume()
    }

    // MARK: - Display Resolution & Hotplug

    public func refreshTargetDisplay(logUpdate: Bool) {
        guard var resolved = DisplayResolver.resolve(
            forIndex: config.displayIndex,
            preferAutoDetectM14t: config.autoDetectM14tDisplay
        ) else {
            return
        }

        if !hasAppliedResolutionPreset, config.displayResolutionPreset != .systemDefault {
            hasAppliedResolutionPreset = true
            switch DisplayResolver.applyResolutionPreset(config.displayResolutionPreset, to: resolved.id) {
            case .success(let msg):
                if logUpdate { log("📐 \(msg)") }
                if let updated = DisplayResolver.resolve(
                    forIndex: config.displayIndex,
                    preferAutoDetectM14t: config.autoDetectM14tDisplay
                ) {
                    resolved = updated
                }
            case .failure(let err):
                if logUpdate { log("⚠️  Display resolution switch failed: \(err.localizedDescription)") }
            }
        }

        let changed = (currentDisplay != resolved)
        currentDisplay = resolved
        mapper.displayBounds = resolved.bounds
        mapper.rotationDegrees = resolved.rotationDegrees

        if logUpdate && changed {
            let tag = resolved.isM14t ? "M14t auto-detected" : (resolved.isMain ? "main fallback" : "external")
            let dpiTag = resolved.isHiDPI
                ? "2x HiDPI (\(resolved.pixelWidth)×\(resolved.pixelHeight) px)"
                : "1x (\(resolved.pixelWidth)×\(resolved.pixelHeight) px)"
            log(
                "🖥️  Target display [\(resolved.index)] \"\(resolved.name)\" (\(tag)): " +
                "\(Int(resolved.bounds.width))×\(Int(resolved.bounds.height)) [\(dpiTag)] " +
                "@ (\(Int(resolved.bounds.minX)),\(Int(resolved.bounds.minY))) " +
                "rot=\(resolved.rotationDegrees)°"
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
            registerRawInputReportCallback(for: device)
            ensureWacomStylusAndTouchMode(for: device)
        }

        refreshTargetDisplay(logUpdate: true)
        resolveCalibration()
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        log("🔌 Touch device disconnected")
        let devPtr = Unmanaged.passUnretained(device).toOpaque()
        if let buf = rawReportBuffers.removeValue(forKey: devPtr) {
            buf.deallocate()
        }
        pendingRawStylusSample = nil
        fingerSlots = fingerSlots.filter { $0.key.device != devPtr }
        let releaseActions = gestureEngine.reset()
        emitter.execute(releaseActions)
        isTouchActive = false
    }

    private func registerRawInputReportCallback(for device: IOHIDDevice) {
        let devPtr = Unmanaged.passUnretained(device).toOpaque()
        guard rawReportBuffers[devPtr] == nil else { return }

        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: rawReportBufferSize)
        buffer.initialize(repeating: 0, count: rawReportBufferSize)
        rawReportBuffers[devPtr] = buffer

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(
            device,
            buffer,
            rawReportBufferSize,
            { ctx, _, _, type, reportID, reportPtr, reportLength in
                guard type == kIOHIDReportTypeInput, reportLength > 0 else { return }
                HIDTouchDriver.from(ctx).handleRawInputReport(
                    reportID: UInt8(truncatingIfNeeded: reportID),
                    reportPtr: reportPtr,
                    length: reportLength
                )
            },
            context
        )
    }

    /// Queries and wakes the Wacom M14t mode feature report (`0x02`) on connect so active pen
    /// and multi-touch reporting remain active across sleep/wake and restarts.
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
        guard reportID == HID.ReportID.stylus || reportID == HID.ReportID.stylusVendor else {
            return
        }
        var bytes = Array(UnsafeBufferPointer(start: reportPtr, count: length))
        // Ensure leading byte is the reportID if IOKit stripped or preserved it
        if bytes.first != reportID {
            bytes.insert(reportID, at: 0)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if case let .stylus(sample) = reportParser.parse(bytes: bytes, timestamp: now) {
            pendingRawStylusSample = sample
            lastStylusPacketTime = now
            if sample.inRange || sample.isTipTouching || sample.barrelSwitch || sample.isTopButtonActive {
                lastTouchOrStylusActivityTime = now
            }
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

        if reportID == UInt32(HID.ReportID.multiTouch) {
            hasSeenPrimaryReport0x0C = true
        } else if reportID == UInt32(HID.ReportID.secondaryTouch) && hasSeenPrimaryReport0x0C {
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
        let isTouchReport = (reportID == UInt32(HID.ReportID.multiTouch) || reportID == UInt32(HID.ReportID.secondaryTouch))
        if !isTouchReport && (
            reportID == UInt32(HID.ReportID.stylus) ||
            reportID == UInt32(HID.ReportID.stylusVendor) ||
            parentUsage == HID.Digitizer.stylus.rawValue
        ) {
            let device = IOHIDElementGetDevice(element)
            let devPtr = Unmanaged.passUnretained(device).toOpaque()
            // If raw input report decoding is registered for this device, it already captures complete atomic 0x06/0x0B packets.
            guard rawReportBuffers[devPtr] == nil else { return }
            updateStylusElement(page: page, usage: usage, intVal: intVal, logicalMax: logicalMax)
            lastStylusPacketTime = ProcessInfo.processInfo.systemUptime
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
                slot.hasX = false
                slot.hasY = false
            }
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

        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            guard let self else { return }
            self.frameFlushScheduled = false
            self.flushCoalescedFrame()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func flushCoalescedFrame() {
        let now = ProcessInfo.processInfo.systemUptime

        if let cur = currentDisplay, cur.isMain && !cur.isM14t {
            refreshTargetDisplay(logUpdate: true)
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
        for (_, slot) in sortedSlots where slot.tipSwitch && (slot.hasX || slot.hasY || slot.rawX > 0 || slot.rawY > 0) {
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

        guard !activeMapped.isEmpty || previousActiveFingerCount > 0 else { return }
        previousActiveFingerCount = activeMapped.count
        isTouchActive = !activeMapped.isEmpty || gestureEngine.isStylusInRange
        if !activeMapped.isEmpty {
            lastTouchOrStylusActivityTime = now
            recordTouchMovedCursorToExternal()
        }

        let actions = gestureEngine.processFrame(contacts: activeMapped, timestamp: now)
        if !actions.isEmpty {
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
        if !actions.isEmpty {
            if config.debugMode {
                log("✏️  stylus → \(actions)")
            }
            emitter.execute(actions)
        }
    }

    private func clearActiveFingerSlots() {
        for key in fingerSlots.keys {
            fingerSlots[key]?.tipSwitch = false
            fingerSlots[key]?.hasX = false
            fingerSlots[key]?.hasY = false
        }
        previousActiveFingerCount = 0
    }

    // MARK: - Hold Watchdog Timer

    private func startHoldWatchdog() {
        holdTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(40), repeating: .milliseconds(40))
        timer.setEventHandler { [weak self] in
            guard let self, (self.isTouchActive || self.gestureEngine.isStylusInRange) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let actions = self.gestureEngine.checkTimeouts(now: now)
            if !actions.isEmpty {
                self.log("⏱️  hold → \(actions)")
                self.emitter.execute(actions)
            }
            if !self.gestureEngine.isStylusInRange && self.previousActiveFingerCount == 0 {
                self.isTouchActive = false
            }
        }
        self.holdTimer = timer
        timer.resume()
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
            oldConfig.autoDetectM14tDisplay != newConfig.autoDetectM14tDisplay ||
            oldConfig.displayResolutionPreset != newConfig.displayResolutionPreset {
            refreshTargetDisplay(logUpdate: true)
        }

        if oldConfig.autoCalibrate != newConfig.autoCalibrate ||
            oldConfig.manualXMin != newConfig.manualXMin ||
            oldConfig.manualXMax != newConfig.manualXMax ||
            oldConfig.manualYMin != newConfig.manualYMin ||
            oldConfig.manualYMax != newConfig.manualYMax {
            resolveCalibration()
        }

        if newConfig.returnCursorToMainDisplay || newConfig.stylusEnabled {
            setupCursorAutoReturnTap()
        } else {
            tearDownCursorAutoReturnTap()
        }

        updateDaemonState()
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

    private func setupCursorAutoReturnTap() {
        guard config.returnCursorToMainDisplay || config.stylusEnabled else {
            tearDownCursorAutoReturnTap()
            return
        }
        guard eventTap == nil else { return }
        guard isAccessibilityTrusted else { return }

        let mask: CGEventMask = (1 << CGEventType.mouseMoved.rawValue) |
                                (1 << CGEventType.leftMouseDown.rawValue) |
                                (1 << CGEventType.leftMouseUp.rawValue) |
                                (1 << CGEventType.rightMouseDown.rawValue) |
                                (1 << CGEventType.rightMouseUp.rawValue) |
                                (1 << CGEventType.otherMouseDown.rawValue) |
                                (1 << CGEventType.otherMouseUp.rawValue) |
                                (1 << CGEventType.scrollWheel.rawValue) |
                                (1 << CGEventType.leftMouseDragged.rawValue) |
                                (1 << CGEventType.rightMouseDragged.rawValue) |
                                (1 << CGEventType.otherMouseDragged.rawValue) |
                                (1 << CGEventType.tabletPointer.rawValue) |
                                (1 << CGEventType.tabletProximity.rawValue)

        let context = Unmanaged.passUnretained(self).toOpaque()

        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { (proxy, type, event, refcon) -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let driver = Unmanaged<HIDTouchDriver>.fromOpaque(refcon).takeUnretainedValue()
                return driver.handleGlobalMouseEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: context
        )

        guard let tap = tap else {
            log("⚠️  Could not create global pointer/tablet event tap (check Accessibility permission)")
            return
        }

        self.eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.eventTapRunLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        CGEvent.tapEnable(tap: tap, enable: true)
        log("🔄 Native tablet filter & pointer tracking tap enabled")
    }

    private func tearDownCursorAutoReturnTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = eventTapRunLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
                self.eventTapRunLoopSource = nil
            }
            self.eventTap = nil
        }
        cursorMovedByTouchToExternal = false
        lastMainDisplayPosition = nil
    }

    private func handleGlobalMouseEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Always pass synthetic events generated by our own M14t driver untouched.
        if event.getIntegerValueField(.eventSourceUserData) == MouseEmitter.syntheticEventUserData {
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        let stylusRecentlyActive = config.stylusEnabled && (
            gestureEngine.isStylusInRange || (now - lastStylusPacketTime) < 0.25
        )
        let mouseSubtype = event.getIntegerValueField(.mouseEventSubtype)
        let isNativeTabletEvent =
            type == .tabletPointer ||
            type == .tabletProximity ||
            mouseSubtype == 1 ||
            mouseSubtype == 2

        // Suppress macOS's built-in AppleUserHIDEventDriver events from the M14t Wacom digitizer,
        // which otherwise jump the cursor to the Main Display (0,0) and fight our M14t mapping.
        if config.stylusEnabled && (isNativeTabletEvent || (stylusRecentlyActive && type != .scrollWheel)) {
            if isNativeTabletEvent {
                let vid = Int(event.getIntegerValueField(.tabletProximityEventVendorID))
                if vid == 0 || HID.Hardware.wacomVendorIDs.contains(vid) || stylusRecentlyActive {
                    return nil
                }
            } else if stylusRecentlyActive {
                return nil
            }
        }

        guard config.returnCursorToMainDisplay else {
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
        guard !isTouchActive,
              !gestureEngine.isStylusInRange,
              (now - lastTouchOrStylusActivityTime) >= 0.35 else {
            return Unmanaged.passUnretained(event)
        }

        // Only return if cursor was specifically moved to external display by touch or Smart Pencil.
        guard cursorMovedByTouchToExternal else {
            return Unmanaged.passUnretained(event)
        }

        let mainID = CGMainDisplayID()
        let mainBounds = CGDisplayBounds(mainID)

        // If pointer is already on main display, reset flag without jumping
        if mainBounds.contains(event.location) {
            cursorMovedByTouchToExternal = false
            lastMainDisplayPosition = nil
            return Unmanaged.passUnretained(event)
        }

        cursorMovedByTouchToExternal = false

        let targetPoint: CGPoint
        if let saved = lastMainDisplayPosition, mainBounds.contains(saved) {
            targetPoint = saved
        } else {
            targetPoint = CGPoint(x: mainBounds.midX, y: mainBounds.midY)
        }
        lastMainDisplayPosition = nil

        if config.debugMode {
            log("🎯 Auto-returning pointer to main display: \(targetPoint)")
        }

        CGWarpMouseCursorPosition(targetPoint)
        event.location = targetPoint

        return Unmanaged.passUnretained(event)
    }

    private func recordTouchMovedCursorToExternal() {
        guard config.returnCursorToMainDisplay else { return }
        guard let current = currentDisplay, !current.isMain else { return }

        if !cursorMovedByTouchToExternal {
            let mainID = CGMainDisplayID()
            let mainBounds = CGDisplayBounds(mainID)
            if let currentPos = currentCursorPosition(), mainBounds.contains(currentPos) {
                lastMainDisplayPosition = currentPos
            }
            cursorMovedByTouchToExternal = true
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
