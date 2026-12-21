import AppKit
import ScreenCaptureKit
import Vision

struct WindowExcerpt {
    let source: String
    let lines: [String]

    // Nearest lines first. No raw text or image is persisted.
    static func clean(_ candidates:[String], excluding draft:String) -> [String] {
        let reject = #"(?i)(?:password|passcode|security code|verification code|one.time code|验证码|密码|密钥|secret|api[ _-]?key|bearer\s|private key|token\s*[:=]|sk-|ghp_|xox[baprs]-|https?://|\S+@\S+\.|(?:\d[ -]?){6,}|[a-zA-Z0-9_+/=-]{28,})"#
        let blocked = Set(draft.split(whereSeparator: \.isNewline).map { String($0).trimmed.lowercased() })
        var found = [String]()
        for candidate in candidates.prefix(32) {
            let text = candidate.trimmed
            guard text.count >= 4, text.count <= 420, text.contains(where: { $0.isLetter }),
                  !blocked.contains(text.lowercased()), !text.localizedCaseInsensitiveContains(draft.trimmed),
                  text.range(of:reject, options:.regularExpression) == nil else { continue }
            found.append(text)
        }
        return Array(WritingContext.unique(found).prefix(5))
    }

    static func nearby<E>(_ selection:Selection<E>) -> [String] {
        guard selection.verified, let span = selection.range, let text = selection.document as NSString? else { return [] }
        let start = max(0,span.location-500), end = NSMaxRange(span)
        let before = text.substring(with:NSRange(location:start,length:span.location-start))
        let after = text.substring(with:NSRange(location:end,length:min(300,text.length-end)))
        let left = before.components(separatedBy:.newlines).reversed().filter { !$0.trimmed.isEmpty }
        let right = after.components(separatedBy:.newlines).filter { !$0.trimmed.isEmpty }
        return clean(Array(left.prefix(2)) + Array(right.prefix(1)),excluding:selection.text)
    }

    static func recognize(_ image:CGImage) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans","en-US"]
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage:image,options:[:]).perform([request])
        return (request.results ?? []).sorted { $0.boundingBox.midY < $1.boundingBox.midY }
            .compactMap { observation in
                guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.45 else { return nil }
                return candidate.string
            }
    }
}

extension Desktop {
    private func frameOf(_ element:AXUIElement) -> CGRect? {
        guard let p = value(element,"AXPosition"), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = value(element,"AXSize"), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue,.cgPoint,&point), AXValueGetValue(s as! AXValue,.cgSize,&size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin:point,size:size)
    }

    private func element(_ parent:AXUIElement,_ attribute:String) -> AXUIElement? {
        guard let x = value(parent,attribute), CFGetTypeID(x) == AXUIElementGetTypeID() else { return nil }
        return (x as! AXUIElement)
    }

    // Sample only the column immediately above the editor. Traversing the
    // entire accessibility tree can include hidden tabs and other threads.
    private func visibleLines(_ root:AXUIElement, window:AXUIElement, area:CGRect) -> [String]? {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        var lines = [String]()
        var visited = Set<CFHashCode>()
        for y in stride(from:area.maxY-9,through:area.minY,by:-17) {
            for x in [area.minX + min(96,area.width*0.25), area.midX] {
                if ProcessInfo.processInfo.systemUptime > deadline { return lines }
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(root,Float(x),Float(y),&hit) == .success,
                      let item = hit, visited.insert(CFHash(item)).inserted,
                      element(item,"AXWindow") == window else { continue }
                if value(item,"AXProtectedContent") as? Bool == true ||
                    (value(item,"AXSubrole") as? String ?? "").lowercased().contains("secure") { return nil }
                guard value(item,"AXRole") as? String == "AXStaticText",
                      let bounds = frameOf(item), area.contains(CGPoint(x:bounds.midX,y:bounds.midY)),
                      let text = value(item,"AXValue") as? String, text.count <= 900 else { continue }
                lines += text.components(separatedBy:.newlines).reversed()
                if lines.count >= 12 { return lines }
            }
        }
        return lines
    }

    func excerpt(_ original:Selection<Element>) async -> WindowExcerpt? {
        let root = AXUIElementCreateApplication(original.pid)
        AXUIElementSetMessagingTimeout(root,0.06)
        guard !Task.isCancelled, original.verified, (try? recheck(original)) == original,
              let window = element(root,"AXFocusedWindow"), element(original.element,"AXWindow") == window else { return nil }
        func valid() -> Bool {
            !Task.isCancelled && element(root,"AXFocusedWindow") == window && (try? recheck(original)) == original
        }
        let nearby = WindowExcerpt.nearby(original)
        if !nearby.isEmpty { return WindowExcerpt(source:"Editor",lines:nearby) }
        guard let bounds = frameOf(window), let field = frameOf(original.element) else { return nil }
        let band = CGRect(x:field.minX,y:field.minY-310,width:field.width,height:306)
            .intersection(bounds.insetBy(dx:4,dy:42))
        guard band.width >= 120, band.height >= 40, valid(),
              let visible = visibleLines(root,window:window,area:band) else { return nil }
        let lines = WindowExcerpt.clean(visible,excluding:original.text)
        guard valid() else { return nil }
        if !lines.isEmpty { return WindowExcerpt(source:"Accessibility",lines:lines) }
        guard CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true),
              valid(), frameOf(window) == bounds, frameOf(original.element) == field else { return nil }
        let matches = content.windows.filter {
            $0.owningApplication?.processID == original.pid && $0.windowLayer == 0 &&
            abs($0.frame.minX-bounds.minX) < 2 && abs($0.frame.minY-bounds.minY) < 2 &&
            abs($0.frame.width-bounds.width) < 2 && abs($0.frame.height-bounds.height) < 2 &&
            (original.windowTitle?.isEmpty != false || $0.title == original.windowTitle)
        }
        guard matches.count == 1, let target = matches.first else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow:target)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.sourceRect = band.offsetBy(dx:-bounds.minX,dy:-bounds.minY)
        let scale = min(2,1800/band.width)
        config.width = Int(band.width*scale)
        config.height = Int(band.height*scale)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config),
              valid(), frameOf(window) == bounds, frameOf(original.element) == field else { return nil }
        let result = await Task.detached(priority:.userInitiated) { try? WindowExcerpt.recognize(image) }.value
        guard valid(), let result else { return nil }
        let ocr = WindowExcerpt.clean(result,excluding:original.text)
        return ocr.isEmpty ? nil : WindowExcerpt(source:"Local OCR",lines:ocr)
    }
}
