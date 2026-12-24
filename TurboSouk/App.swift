import UIKit
import WebKit
import Network
import CryptoKit

let PORTA: UInt16 = 8071

/// Serve o jogo e repassa as mensagens da sala na rede local (mesmo protocolo da versão Android).
final class Servidor {
    private let fila = DispatchQueue(label: "souk.servidor")
    private var ouvinte: NWListener?
    private let pagina: Data
    private var anf: Con?
    private var jog: [String: Con] = [:]
    private var seq = 1
    var nome = ""

    init() {
        let u = Bundle.main.url(forResource: "index", withExtension: "html")
        pagina = u.flatMap { try? Data(contentsOf: $0) } ?? Data()
    }

    func liga(_ pronto: @escaping () -> Void) {
        fila.async { [self] in
            ouvinte?.cancel()
            let tcp = NWProtocolTCP.Options(); tcp.noDelay = true
            let p = NWParameters(tls: nil, tcp: tcp); p.allowLocalEndpointReuse = true
            guard let l = try? NWListener(using: p, on: NWEndpoint.Port(rawValue: PORTA)!) else { DispatchQueue.main.async(execute: pronto); return }
            ouvinte = l; var avisou = false
            l.stateUpdateHandler = { e in
                switch e { case .ready, .failed: if !avisou { avisou = true; DispatchQueue.main.async(execute: pronto) }; default: break }
            }
            l.newConnectionHandler = { [weak self] c in guard let s = self else { return }; c.start(queue: s.fila); s.cabecalho(c, Data()) }
            l.start(queue: fila)
        }
    }

    private func cabecalho(_ c: NWConnection, _ antes: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] d, _, fim, erro in
            guard let s = self else { return }
            var b = antes; if let d = d { b.append(d) }
            if let r = b.range(of: Data("\r\n\r\n".utf8)) {
                s.atende(c, String(decoding: b[..<r.lowerBound], as: UTF8.self), Data(b[r.upperBound...]))
            } else if fim || erro != nil || b.count > 16384 { c.cancel() } else { s.cabecalho(c, b) }
        }
    }

    private func atende(_ c: NWConnection, _ cab: String, _ resto: Data) {
        let l = cab.components(separatedBy: "\r\n"), p = l[0].split(separator: " ")
        guard p.count >= 2 else { c.cancel(); return }
        let cam = String(p[1])
        if let k = l.first(where: { $0.lowercased().hasPrefix("sec-websocket-key:") }) {
            let chave = k.dropFirst(18).trimmingCharacters(in: .whitespaces)
            let a = Data(Insecure.SHA1.hash(data: Data((chave + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            c.send(content: Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(a)\r\n\r\n".utf8), completion: .contentProcessed { _ in })
            var local = false
            if case .hostPort(let h, _) = c.endpoint { let t = "\(h)"; local = t.hasPrefix("127.") || t.hasPrefix("::1") || t.hasPrefix("::ffff:127.") }
            entra(Con(c, self, cam.hasSuffix("?h") && local), resto); return
        }
        let html = cam == "/" || cam.hasPrefix("/?")
        let corpo = cam.hasPrefix("/sala") ? Data((anf == nil ? "" : nome).utf8) : html ? pagina : Data()
        var r = Data("HTTP/1.1 200 OK\r\nContent-Type: \(html ? "text/html" : "text/plain"); charset=utf-8\r\nContent-Length: \(corpo.count)\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        r.append(corpo)
        c.send(content: r, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }

    private func entra(_ q: Con, _ resto: Data) {
        if q.h { let v = anf; anf = q; q.id = "h"; v?.fecha(); q.manda("h|ok") }
        else if anf == nil { q.manda("x|nao"); fila.asyncAfter(deadline: .now() + 0.3) { q.fecha() }; return }
        else { q.id = "j\(seq)"; seq += 1; jog[q.id] = q; q.manda(q.id + "|ok") }
        q.le(resto)
    }

    fileprivate func chegou(_ q: Con, _ s: String) {
        if q.h {
            guard let p = s.firstIndex(of: "|") else { return }
            let alvo = String(s[..<p]), t = "h" + s[p...]
            if alvo == "*" { jog.values.forEach { $0.manda(t) } } else { jog[alvo]?.manda(t) }
        } else { anf?.manda(q.id + "|" + s) }
    }

    fileprivate func saiu(_ q: Con) {
        if q.h { if anf === q { anf = nil; let l = Array(jog.values); jog = [:]; l.forEach { $0.fecha() } } }
        else if jog.removeValue(forKey: q.id) != nil { anf?.manda(q.id + "|-") }
    }
}

final class Con {
    let c: NWConnection; let h: Bool; var id = ""
    private weak var s: Servidor?; private var b = [UInt8](), msg = [UInt8](), morto = false
    init(_ c: NWConnection, _ s: Servidor, _ h: Bool) { self.c = c; self.s = s; self.h = h }
    func fecha() { if morto { return }; morto = true; c.cancel(); s?.saiu(self) }
    func manda(_ t: String) { quadro(1, Array(t.utf8)) }
    private func quadro(_ op: UInt8, _ d: [UInt8]) {
        if morto { return }
        var q: [UInt8] = [0x80 | op]; let n = d.count
        if n < 126 { q.append(UInt8(n)) } else if n < 65536 { q += [126, UInt8(n >> 8), UInt8(n & 255)] } else { q.append(127); for i in stride(from: 56, through: 0, by: -8) { q.append(UInt8((n >> i) & 255)) } }
        c.send(content: Data(q + d), completion: .contentProcessed { [weak self] e in if e != nil { self?.fecha() } })
    }
    func le(_ d: Data) {
        b += Array(d); trata(); if morto { return }
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, fim, e in
            guard let q = self else { return }
            if fim || e != nil { q.fecha(); return }
            q.le(d ?? Data())
        }
    }
    private func trata() {
        while !morto, b.count >= 2 {
            let op = b[0] & 15, ult = b[0] & 128 != 0, mas = b[1] & 128 != 0; var n = Int(b[1] & 127), i = 2
            if n == 126 { if b.count < 4 { return }; n = Int(b[2]) << 8 | Int(b[3]); i = 4 } else if n == 127 { if b.count < 10 { return }; n = 0; for k in 2..<10 { n = n << 8 | Int(b[k]) }; i = 10 }
            if n < 0 || n > 1 << 20 { fecha(); return }
            let f = i + (mas ? 4 : 0); if b.count < f + n { return }
            var d = Array(b[f..<(f + n)]); if mas { for k in 0..<n { d[k] ^= b[i + (k & 3)] } }
            b.removeFirst(f + n)
            switch op { case 8: fecha(); return; case 9: quadro(10, d); case 10: break
            default: msg += d; if ult { let t = String(decoding: msg, as: UTF8.self); msg = []; s?.chegou(self, t) } }
        }
    }
}

func meuIP() -> String {
    var r = "", melhor = -1; var p: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&p) == 0 else { return "" }; defer { freeifaddrs(p) }
    var q = p
    while let i = q {
        defer { q = i.pointee.ifa_next }
        guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
        let n = String(cString: i.pointee.ifa_name), v = n == "en0" ? 3 : n.hasPrefix("bridge") ? 2 : -1
        var h = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if v > melhor, getnameinfo(a, socklen_t(a.pointee.sa_len), &h, socklen_t(h.count), nil, 0, NI_NUMERICHOST) == 0 { melhor = v; r = String(cString: h) }
    }
    return r
}

final class Tela: UIViewController, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    let sv = Servidor(); var w: WKWebView!
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = UIColor(red: 0.91, green: 0.945, blue: 0.97, alpha: 1)
        let k = WKWebViewConfiguration(); k.allowsInlineMediaPlayback = true; k.mediaTypesRequiringUserActionForPlayback = []
        k.userContentController.add(self, name: "sala")
        k.userContentController.addUserScript(WKUserScript(source: "window.Android={ip:()=>prompt('ip')||'',sala:n=>webkit.messageHandlers.sala.postMessage(n||'')};", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        w = WKWebView(frame: view.bounds, configuration: k); w.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        w.isOpaque = false; w.backgroundColor = view.backgroundColor; w.scrollView.isScrollEnabled = false; w.scrollView.bounces = false; w.scrollView.contentInsetAdjustmentBehavior = .never
        w.uiDelegate = self; w.navigationDelegate = self; view.addSubview(w); abre()
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in self?.sv.liga {} }
    }
    func abre() { sv.liga { [weak self] in self?.w.load(URLRequest(url: URL(string: "http://localhost:\(PORTA)/")!)) } }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { abre() }
    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) { sv.nome = m.body as? String ?? "" }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) { completionHandler(prompt == "ip" ? meuIP() : nil) }
}

@main
final class App: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        a.isIdleTimerDisabled = true; let j = UIWindow(frame: UIScreen.main.bounds); j.rootViewController = Tela(); j.makeKeyAndVisible(); window = j; return true
    }
}
