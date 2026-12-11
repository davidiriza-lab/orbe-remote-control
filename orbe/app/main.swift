// Orbe — un orbe naranja con el robotcito de Claude Code adentro, en el escritorio que brilla mientras `claude remote-control` está encendido.
// Si se apaga, tocarlo lo vuelve a encender (dentro de tmux, sin ventana de Terminal).
//
// Modos de línea de comandos (para el instalador y las pruebas):
//   --captura <ruta.png> <encendido|apagado|encendiendo>   dibuja el orbe en un PNG y sale
//   --icono <ruta.png>                                       dibuja el ícono de la app (1024 px) y sale
//   --listar                                                 imprime los remote-control encontrados y sale
//   --al-iniciar-sesion                                      lo pasa el LaunchAgent; puede encender remote-control
// Variable ORBE_SIMULAR=apagado: finge que no hay ningún remote-control y no arranca nada de verdad.

import Cocoa
import QuartzCore
import Darwin

// MARK: - Ajustes

let HOME = NSHomeDirectory()
let SESION_TMUX = "orbe-rc"
let SOCKET_TMUX = "orbe"
let DIR_SOPORTE = HOME + "/Library/Application Support/Orbe"
let DIR_LOGS = HOME + "/Library/Logs/Orbe"
let BITACORA = DIR_LOGS + "/orbe.log"
let ULTIMA_CAIDA = DIR_LOGS + "/ultima-caida.txt"
let AGENTE = HOME + "/Library/LaunchAgents/io.github.davidiriza-lab.orbe.plist"
let SIMULAR = ProcessInfo.processInfo.environment["ORBE_SIMULAR"] == "apagado"
let ajustes = UserDefaults.standard

enum Pref {
    static let carpeta = "carpeta"
    static let siempreEncima = "siempreEncima"
    static let reencender = "reencender"
    static let encenderAlIniciar = "encenderAlIniciar"
    static let x = "posX"
    static let y = "posY"
}

func carpetaTrabajo() -> String { ajustes.string(forKey: Pref.carpeta) ?? HOME + "/proyectos" }

/// remote-control se niega a arrancar sin terminal en una carpeta no confiable (y en ~ la confianza no se guarda).
func carpetaConfiable(_ carpeta: String) -> Bool {
    guard let datos = FileManager.default.contents(atPath: HOME + "/.claude.json"),
          let json = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
          let proyectos = json["projects"] as? [String: Any] else { return true }  // si no se puede leer, que lo diga claude
    let real = (carpeta as NSString).resolvingSymlinksInPath
    return proyectos.contains { clave, valor in
        guard let v = valor as? [String: Any], v["hasTrustDialogAccepted"] as? Bool == true else { return false }
        return real == clave || real.hasPrefix(clave.hasSuffix("/") ? clave : clave + "/")
    }
}

func corta(_ ruta: String) -> String {
    ruta == HOME ? "~" : (ruta.hasPrefix(HOME + "/") ? "~" + ruta.dropFirst(HOME.count) : ruta)
}

func rutaTmux() -> String? {
    ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].first {
        FileManager.default.isExecutableFile(atPath: $0)
    }
}

// MARK: - Bitácora (corta, se recorta sola)

func anotar(_ texto: String) {
    let fm = FileManager.default
    try? fm.createDirectory(atPath: DIR_LOGS, withIntermediateDirectories: true)
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let linea = "\(f.string(from: Date()))  \(texto)\n"
    if let h = FileHandle(forWritingAtPath: BITACORA) {
        h.seekToEndOfFile()
        h.write(linea.data(using: .utf8)!)
        let tam = h.offsetInFile
        h.closeFile()
        if tam > 64_000, let todo = try? String(contentsOfFile: BITACORA, encoding: .utf8) {
            let ultimas = todo.split(separator: "\n", omittingEmptySubsequences: false).suffix(300)
            try? ultimas.joined(separator: "\n").write(toFile: BITACORA, atomically: true, encoding: .utf8)
        }
    } else {
        try? linea.write(toFile: BITACORA, atomically: true, encoding: .utf8)
    }
}

// MARK: - Comandos

@discardableResult
func correr(_ exe: String, _ args: [String], capturar: Bool = true) -> (estado: Int32, salida: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    var entorno = ProcessInfo.processInfo.environment
    entorno["LANG"] = entorno["LANG"] ?? "es_MX.UTF-8"
    entorno["PATH"] = "\(HOME)/.local/bin:/opt/homebrew/bin:/usr/local/bin:" + (entorno["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
    entorno.removeValue(forKey: "TMUX")
    p.environment = entorno
    // Al arrancar el servidor de tmux no se usa una tubería: el servidor queda vivo y la dejaría abierta.
    let tubo = Pipe()
    if capturar {
        p.standardOutput = tubo
        p.standardError = tubo
    } else {
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
    }
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "\(error)") }
    var datos = Data()
    if capturar { datos = tubo.fileHandleForReading.readDataToEndOfFile() }
    p.waitUntilExit()
    return (p.terminationStatus, String(data: datos, encoding: .utf8) ?? "")
}

@discardableResult
func tmux(_ args: [String], capturar: Bool = true) -> (estado: Int32, salida: String) {
    guard let t = rutaTmux() else { return (-1, "no hay tmux") }
    return correr(t, ["-u", "-L", SOCKET_TMUX, "-f", DIR_SOPORTE + "/tmux.conf"] + args, capturar: capturar)
}

// MARK: - Detección de procesos `claude remote-control` (sin lanzar subprocesos)

struct ProcesoRC {
    let pid: pid_t
    let carpeta: String
    let delOrbe: Bool
}

private var bufferArgs = [UInt8]()

func cadena<T>(_ tupla: T, capacidad: Int) -> String {
    var copia = tupla
    return withUnsafePointer(to: &copia) {
        $0.withMemoryRebound(to: CChar.self, capacity: capacidad) { String(cString: $0) }
    }
}

func argumentos(de pid: pid_t) -> [String] {
    if bufferArgs.isEmpty {
        var argmax: Int32 = 0
        var tam = MemoryLayout<Int32>.size
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        sysctl(&mib, 2, &argmax, &tam, nil, 0)
        bufferArgs = [UInt8](repeating: 0, count: Int(max(argmax, 4096)))
    }
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var tam = bufferArgs.count
    guard sysctl(&mib, 3, &bufferArgs, &tam, nil, 0) == 0, tam > 4 else { return [] }
    let argc = Int(bufferArgs.withUnsafeBytes { $0.load(as: Int32.self) })
    var i = 4
    while i < tam && bufferArgs[i] != 0 { i += 1 }   // ruta del ejecutable
    while i < tam && bufferArgs[i] == 0 { i += 1 }   // relleno
    var args: [String] = []
    while args.count < min(argc, 3) && i < tam {
        let inicio = i
        while i < tam && bufferArgs[i] != 0 { i += 1 }
        args.append(String(decoding: bufferArgs[inicio..<i], as: UTF8.self))
        i += 1
    }
    return args
}

func carpeta(de pid: pid_t) -> String {
    var info = proc_vnodepathinfo()
    let n = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size))
    guard n > 0 else { return "?" }
    return cadena(info.pvi_cdir.vip_path, capacidad: Int(MAXPATHLEN))
}

func procesosRemoteControl() -> [ProcesoRC] {
    if SIMULAR { return [] }
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
    var tam = 0
    guard sysctl(&mib, 4, nil, &tam, nil, 0) == 0 else { return [] }
    let paso = MemoryLayout<kinfo_proc>.stride
    var lista = [kinfo_proc](repeating: kinfo_proc(), count: tam / paso + 32)
    tam = lista.count * paso
    guard sysctl(&mib, 4, &lista, &tam, nil, 0) == 0 else { return [] }
    lista = Array(lista.prefix(tam / paso))

    var nombres: [pid_t: String] = [:]
    for p in lista { nombres[p.kp_proc.p_pid] = cadena(p.kp_proc.p_comm, capacidad: Int(MAXCOMLEN) + 1) }

    var encontrados: [ProcesoRC] = []
    for p in lista {
        let pid = p.kp_proc.p_pid
        guard p.kp_proc.p_stat != SZOMB, let nombre = nombres[pid] else { continue }
        // Filtro barato antes de leer argumentos: el binario de Claude se llama "claude" o por su versión.
        guard nombre.contains("claude") || nombre == "node" || nombre.first?.isNumber == true else { continue }
        let args = argumentos(de: pid)
        guard args.count >= 2, (args[0] as NSString).lastPathComponent == "claude" || args[0].hasSuffix("/claude"),
              args[1] == "remote-control" else { continue }
        let padre = nombres[p.kp_eproc.e_ppid] ?? ""
        encontrados.append(ProcesoRC(pid: pid, carpeta: carpeta(de: pid), delOrbe: padre.hasPrefix("tmux")))
    }
    return encontrados.sorted { $0.pid < $1.pid }
}

// MARK: - El orbe (dibujo)
//
// Todo se anima con Core Animation (lo dibuja el servidor de ventanas): la app no gasta CPU al animar.
// Capas, de atrás hacia adelante: halo · mitad trasera de los anillos · cuerpo (esfera, plasma, núcleo,
// sombra de borde, borde de luz, reflejo) · mitad delantera de los anillos · pulso.

enum Estado { case apagado, encendiendo, encendido }

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a).cgColor
}

/// El robotcito de Claude Code, tal como sale en la terminal al abrir `claude`:
///
///      ▐▛███▜▌
///     ▝▜█████▛▘
///       ▘▘ ▝▝
///
/// Cada carácter son 2×2 cuartos de bloque, y un cuarto mide el doble de alto que de ancho.
/// Cuadrícula de 17 columnas × 5 filas (fila 0 arriba); los ojos son ranuras verticales.
enum Robot {
    static let ojos: [(Int, Int)] = [(5, 1), (12, 1)]
    static let pixeles: [(Int, Int)] = {
        var p: [(Int, Int)] = []
        for x in 3...14 { for f in 0...3 where !ojos.contains(where: { $0 == (x, f) }) { p.append((x, f)) } }
        p += [(1, 2), (2, 2), (15, 2), (16, 2)]          // brazos
        p += [(4, 4), (6, 4), (11, 4), (13, 4)]          // patas
        return p
    }()

    /// `ancho` = ancho de un cuarto de bloque; la figura mide 16 × ancho por 10 × ancho.
    static func rect(_ x: Int, _ f: Int, centro c: CGPoint, ancho w: CGFloat) -> CGRect {
        CGRect(x: c.x + (CGFloat(x) - 9) * w, y: c.y + (2.5 - CGFloat(f) - 1) * 2 * w, width: w, height: 2 * w)
    }

    static func cuerpo(centro c: CGPoint, ancho w: CGFloat) -> CGPath {
        let t = CGMutablePath()
        for (x, f) in pixeles { t.addRect(rect(x, f, centro: c, ancho: w)) }
        return t
    }
}

/// Un anillo orbital inclinado, partido en dos: la mitad de atrás pasa detrás de la esfera
/// y la de adelante (la de abajo, porque se ve un poco desde arriba) pasa por delante.
final class Anillo {
    let atras = CALayer()
    let frente = CALayer()
    let trazos: [CAShapeLayer]        // [atrás, frente]
    let resplandores: [CAShapeLayer]  // [atrás, frente]
    let satelites: [CALayer]          // vacío si no lleva satélite
    let elipse: CGPath
    let punteado: Bool

    init(lado: CGFloat, rx: CGFloat, ry: CGFloat, inclinacion: CGFloat, grosor: CGFloat,
         punteado: Bool, satelite: CGFloat?) {
        self.punteado = punteado
        let c = lado / 2
        elipse = CGPath(ellipseIn: CGRect(x: c - rx, y: c - ry, width: rx * 2, height: ry * 2), transform: nil)
        var t: [CAShapeLayer] = [], r: [CAShapeLayer] = [], s: [CALayer] = []
        for contenedor in [atras, frente] {
            contenedor.frame = CGRect(x: 0, y: 0, width: lado, height: lado)
            contenedor.setAffineTransform(CGAffineTransform(rotationAngle: inclinacion))
            let brillo = CAShapeLayer()
            brillo.path = elipse
            brillo.fillColor = nil
            brillo.lineWidth = grosor * 3.2
            contenedor.addSublayer(brillo)
            let trazo = CAShapeLayer()
            trazo.path = elipse
            trazo.fillColor = nil
            trazo.lineWidth = grosor
            trazo.lineCap = .round
            if punteado { trazo.lineDashPattern = [0, NSNumber(value: Double(grosor * 2.9))] }   // puntos redondos
            contenedor.addSublayer(trazo)
            r.append(brillo); t.append(trazo)
            if let radio = satelite {
                let p = CALayer()
                p.bounds = CGRect(x: 0, y: 0, width: radio * 2, height: radio * 2)
                p.cornerRadius = radio
                p.position = CGPoint(x: c + rx * 0.62, y: c - ry * 0.785)   // reposo: adelante a la derecha
                p.shadowOffset = .zero
                p.shadowRadius = radio * 1.8
                p.shadowOpacity = 1
                contenedor.addSublayer(p)
                s.append(p)
            }
        }
        // Solo la mitad de abajo del anillo delantero (en su propio marco inclinado).
        let mascara = CALayer()
        mascara.frame = CGRect(x: -lado, y: -lado, width: lado * 3, height: lado + c)
        mascara.backgroundColor = color(0, 0, 0)
        frente.mask = mascara
        trazos = t; resplandores = r; satelites = s
    }

    func pintar(trazo: CGColor, resplandor: CGColor, satelite: CGColor, brilloSatelite: CGColor, satelitesVisibles: Bool) {
        trazos.forEach { $0.strokeColor = trazo }
        resplandores.forEach { $0.strokeColor = resplandor }
        satelites.forEach {
            $0.backgroundColor = satelite
            $0.shadowColor = brilloSatelite
            $0.opacity = satelitesVisibles ? 1 : 0
        }
    }

    func animar(vuelta: Double) {
        for p in satelites {
            let a = CAKeyframeAnimation(keyPath: "position")
            a.path = elipse
            a.calculationMode = .paced
            a.duration = vuelta
            a.repeatCount = .infinity
            p.add(a, forKey: "orbita")
        }
        if punteado {
            for t in trazos {
                let a = CABasicAnimation(keyPath: "lineDashPhase")
                a.fromValue = 0
                a.toValue = -t.lineWidth * 2.9 * 8
                a.duration = vuelta
                a.repeatCount = .infinity
                t.add(a, forKey: "flujo")
            }
        }
    }

    func detener() {
        satelites.forEach { $0.removeAllAnimations() }
        trazos.forEach { $0.removeAllAnimations() }
    }
}

final class VistaOrbe: NSView {
    static let lado: CGFloat = 124
    static let diametro: CGFloat = 50

    let d: CGFloat
    let halo = CAGradientLayer()
    let cuerpo = CALayer()
    let esfera = CAGradientLayer()
    let plasma = CAGradientLayer()
    let nucleo = CAGradientLayer()
    let profundidad = CAGradientLayer()
    let robot = CAShapeLayer()
    let ojos = CAShapeLayer()
    let bordeLuz = CAShapeLayer()
    let reflejo = CAGradientLayer()
    let destello = CAGradientLayer()
    let aro = CAShapeLayer()
    let pulso = CAShapeLayer()
    let orbita: Anillo
    let hud: Anillo
    var alTocar: (() -> Void)?
    var alMenu: ((NSEvent) -> Void)?
    var alSoltar: (() -> Void)?
    private var puntoInicio = NSPoint.zero
    private var origenInicio = NSPoint.zero
    private var arrastrando = false
    private(set) var estado: Estado = .apagado

    init(diametro: CGFloat = VistaOrbe.diametro, lado: CGFloat = VistaOrbe.lado) {
        d = diametro
        let c = lado / 2
        let todo = CGRect(x: 0, y: 0, width: lado, height: lado)
        let marco = CGRect(x: c - d / 2, y: c - d / 2, width: d, height: d)
        orbita = Anillo(lado: lado, rx: d * 0.80, ry: d * 0.215, inclinacion: -0.29,
                        grosor: max(0.9, d * 0.02), punteado: false, satelite: max(1.6, d * 0.042))
        hud = Anillo(lado: lado, rx: d * 0.70, ry: d * 0.29, inclinacion: 0.42,
                     grosor: max(1.1, d * 0.026), punteado: true, satelite: nil)
        super.init(frame: todo)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = false

        // Halo: resplandor que se apaga en el borde de la ventana.
        let r = (d / 2) / c
        halo.type = .radial
        halo.frame = todo
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1, y: 1)
        halo.locations = [0, NSNumber(value: Double(r * 0.95)), NSNumber(value: Double(r * 1.22)),
                          NSNumber(value: Double(r + (1 - r) * 0.45)), 1]
        halo.colors = [color(1, 0.78, 0.40, 1), color(1, 0.56, 0.14, 0.78), color(1, 0.46, 0.08, 0.34),
                       color(1, 0.40, 0.05, 0.09), color(1, 0.40, 0.05, 0)]
        layer?.addSublayer(halo)

        layer?.addSublayer(hud.atras)
        layer?.addSublayer(orbita.atras)

        cuerpo.frame = todo
        layer?.addSublayer(cuerpo)

        // Esfera: degradado con la fuente de luz arriba a la izquierda.
        esfera.type = .radial
        esfera.frame = marco
        esfera.cornerRadius = d / 2
        esfera.masksToBounds = true
        esfera.startPoint = CGPoint(x: 0.40, y: 0.60)
        esfera.endPoint = CGPoint(x: 1.12, y: -0.12)
        esfera.locations = [0, 0.18, 0.45, 0.78, 1]
        cuerpo.addSublayer(esfera)

        // Plasma: un remolino cónico que gira despacio dentro del cristal.
        plasma.type = .conic
        plasma.frame = marco
        plasma.cornerRadius = d / 2
        plasma.masksToBounds = true
        plasma.startPoint = CGPoint(x: 0.5, y: 0.5)
        plasma.endPoint = CGPoint(x: 0.5, y: 1)
        plasma.colors = [color(1, 0.95, 0.70, 0), color(1, 0.86, 0.45, 0.55), color(1, 0.55, 0.10, 0),
                         color(0.95, 0.30, 0.02, 0.45), color(1, 0.95, 0.70, 0),
                         color(1, 0.80, 0.35, 0.40), color(1, 0.95, 0.70, 0)]
        plasma.locations = [0, 0.12, 0.30, 0.46, 0.62, 0.80, 1]
        cuerpo.addSublayer(plasma)

        // Núcleo: el punto incandescente del centro.
        nucleo.type = .radial
        nucleo.frame = marco.insetBy(dx: d * 0.08, dy: d * 0.08)
        nucleo.startPoint = CGPoint(x: 0.5, y: 0.5)
        nucleo.endPoint = CGPoint(x: 1, y: 1)
        nucleo.locations = [0, 0.22, 0.55, 1]
        cuerpo.addSublayer(nucleo)

        // Profundidad: oscurece el borde para que se lea como volumen de cristal.
        profundidad.type = .radial
        profundidad.frame = marco
        profundidad.cornerRadius = d / 2
        profundidad.masksToBounds = true
        profundidad.startPoint = CGPoint(x: 0.5, y: 0.5)
        profundidad.endPoint = CGPoint(x: 1, y: 1)
        profundidad.locations = [0, 0.72, 0.92, 1]
        cuerpo.addSublayer(profundidad)

        // El robotcito de Claude Code flotando dentro del cristal; el plasma gira detrás.
        // El ancho del cuarto de bloque se redondea a píxeles enteros para que se vea nítido.
        let w = max(1, (d * 0.04).rounded())
        robot.frame = todo
        robot.path = Robot.cuerpo(centro: CGPoint(x: c, y: c), ancho: w)
        robot.shadowOffset = .zero
        robot.shadowRadius = max(0.8, d * 0.022)
        robot.shouldRasterize = true            // se dibuja una vez; latir solo cambia opacidad y escala
        robot.rasterizationScale = 4
        cuerpo.addSublayer(robot)

        // Ojos en su propia capa para que parpadeen (se encogen hacia su centro).
        let r1 = Robot.rect(Robot.ojos[0].0, Robot.ojos[0].1, centro: CGPoint(x: c, y: c), ancho: w)
        let r2 = Robot.rect(Robot.ojos[1].0, Robot.ojos[1].1, centro: CGPoint(x: c, y: c), ancho: w)
        let caja = r1.union(r2)
        ojos.frame = caja
        let pathOjos = CGMutablePath()
        pathOjos.addRect(r1.offsetBy(dx: -caja.minX, dy: -caja.minY))
        pathOjos.addRect(r2.offsetBy(dx: -caja.minX, dy: -caja.minY))
        ojos.path = pathOjos
        cuerpo.addSublayer(ojos)

        // Borde de luz abajo a la derecha: la luz que atraviesa el cristal.
        let arco = CGMutablePath()
        arco.addArc(center: CGPoint(x: c, y: c), radius: d / 2 - d * 0.04,
                    startAngle: -CGFloat.pi * 0.62, endAngle: -CGFloat.pi * 0.08, clockwise: false)
        bordeLuz.path = arco
        bordeLuz.fillColor = nil
        bordeLuz.lineWidth = max(0.8, d * 0.024)
        bordeLuz.lineCap = .round
        cuerpo.addSublayer(bordeLuz)

        // Reflejo: la ventana de luz arriba a la izquierda, y un destello pequeño y nítido.
        let banda = CAShapeLayer()
        let curva = CGMutablePath()
        curva.addArc(center: CGPoint(x: c, y: c), radius: d / 2 - d * 0.115,
                     startAngle: CGFloat.pi * 0.54, endAngle: CGFloat.pi * 0.93, clockwise: false)
        banda.path = curva
        banda.fillColor = nil
        banda.lineWidth = d * 0.085
        banda.lineCap = .round
        banda.strokeColor = color(0, 0, 0)
        reflejo.frame = todo
        reflejo.startPoint = CGPoint(x: (c - d * 0.1) / lado, y: (c + d * 0.42) / lado)
        reflejo.endPoint = CGPoint(x: (c - d * 0.42) / lado, y: (c + d * 0.05) / lado)
        reflejo.colors = [NSColor(white: 1, alpha: 0.85).cgColor, NSColor(white: 1, alpha: 0.12).cgColor]
        reflejo.mask = banda
        cuerpo.addSublayer(reflejo)

        destello.type = .radial
        destello.frame = CGRect(x: marco.minX + d * 0.30, y: marco.minY + d * 0.74, width: d * 0.11, height: d * 0.11)
        destello.startPoint = CGPoint(x: 0.5, y: 0.5)
        destello.endPoint = CGPoint(x: 1, y: 1)
        destello.colors = [NSColor(white: 1, alpha: 1).cgColor, NSColor(white: 1, alpha: 0).cgColor]
        cuerpo.addSublayer(destello)

        aro.path = CGPath(ellipseIn: marco.insetBy(dx: 0.35, dy: 0.35), transform: nil)
        aro.fillColor = nil
        aro.lineWidth = max(0.7, d * 0.012)
        cuerpo.addSublayer(aro)

        layer?.addSublayer(orbita.frente)
        layer?.addSublayer(hud.frente)

        // Pulso: una onda que sale del orbe.
        pulso.frame = todo
        pulso.path = CGPath(ellipseIn: marco, transform: nil)
        pulso.fillColor = nil
        pulso.lineWidth = max(0.8, d * 0.022)
        pulso.strokeColor = color(1, 0.72, 0.38, 1)
        pulso.opacity = 0
        layer?.addSublayer(pulso)

        poner(.apagado, animar: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func poner(_ nuevo: Estado, animar: Bool = true) {
        estado = nuevo
        let vivo = nuevo != .apagado
        CATransaction.begin()
        CATransaction.setDisableActions(!animar)
        CATransaction.setAnimationDuration(0.6)
        [halo, plasma, nucleo, pulso, robot, ojos].forEach { $0.removeAllAnimations() }
        orbita.detener()
        hud.detener()
        if vivo {
            esfera.colors = [color(1.00, 0.84, 0.56), color(1.00, 0.62, 0.17), color(0.96, 0.43, 0.05),
                             color(0.78, 0.25, 0.02), color(0.50, 0.12, 0.01)]
            nucleo.colors = [color(1, 1, 0.95, 1), color(1, 0.94, 0.70, 0.85), color(1, 0.72, 0.30, 0.30), color(1, 0.6, 0.2, 0)]
            profundidad.colors = [color(0, 0, 0, 0), color(0.35, 0.08, 0, 0), color(0.30, 0.06, 0, 0.28),
                                  color(0.25, 0.04, 0, 0.50)]
            bordeLuz.strokeColor = color(1, 0.90, 0.66, 0.70)
            aro.strokeColor = color(1, 0.86, 0.62, 0.45)
            orbita.pintar(trazo: color(1, 0.80, 0.50, 0.85), resplandor: color(1, 0.55, 0.15, 0.22),
                          satelite: color(1, 0.98, 0.90), brilloSatelite: color(1, 0.60, 0.15), satelitesVisibles: true)
            hud.pintar(trazo: color(1, 0.78, 0.48, 0.55), resplandor: color(1, 0.55, 0.15, 0.08),
                       satelite: color(1, 1, 1), brilloSatelite: color(1, 1, 1), satelitesVisibles: false)
            robot.fillColor = color(1.00, 0.97, 0.91)
            robot.shadowColor = color(0.55, 0.16, 0.0)    // contorno oscuro para que se lea sobre el núcleo
            robot.shadowOpacity = 0.95
            ojos.fillColor = color(0.34, 0.11, 0.02)
            [esfera, profundidad].forEach { $0.opacity = 1 }
            plasma.opacity = 0.6
            nucleo.opacity = 1
            reflejo.opacity = 1
            destello.opacity = 1
            halo.opacity = 1
            hud.atras.opacity = 1; hud.frente.opacity = 1
        } else {
            // Apagado: cristal ahumado con una brasa dormida adentro.
            esfera.colors = [color(0.42, 0.38, 0.36), color(0.25, 0.22, 0.21), color(0.14, 0.12, 0.12),
                             color(0.07, 0.06, 0.06), color(0.03, 0.03, 0.03)]
            nucleo.colors = [color(1, 0.55, 0.18, 0.45), color(0.95, 0.40, 0.08, 0.28), color(0.8, 0.25, 0.03, 0.08), color(0.6, 0.2, 0.02, 0)]
            profundidad.colors = [color(0, 0, 0, 0), color(0, 0, 0, 0), color(0, 0, 0, 0.25), color(0, 0, 0, 0.45)]
            bordeLuz.strokeColor = color(1, 0.70, 0.45, 0.26)
            aro.strokeColor = NSColor(white: 1, alpha: 0.16).cgColor
            orbita.pintar(trazo: NSColor(white: 1, alpha: 0.22).cgColor, resplandor: NSColor(white: 1, alpha: 0).cgColor,
                          satelite: color(0.55, 0.5, 0.48), brilloSatelite: color(0, 0, 0, 0), satelitesVisibles: true)
            hud.pintar(trazo: NSColor(white: 1, alpha: 0).cgColor, resplandor: NSColor(white: 1, alpha: 0).cgColor,
                       satelite: color(0, 0, 0, 0), brilloSatelite: color(0, 0, 0, 0), satelitesVisibles: false)
            robot.fillColor = color(0.96, 0.86, 0.76, 0.30)
            robot.shadowOpacity = 0
            ojos.fillColor = color(0.05, 0.04, 0.04, 0.55)
            esfera.opacity = 0.95
            profundidad.opacity = 1
            plasma.opacity = 0
            nucleo.opacity = 1
            reflejo.opacity = 0.55
            destello.opacity = 0.7
            halo.opacity = 0
            hud.atras.opacity = 0; hud.frente.opacity = 0
        }
        CATransaction.commit()

        guard animar, vivo else { return }
        let rapido = nuevo == .encendiendo
        latir(halo, de: rapido ? 0.15 : 0.62, a: 1, escala: rapido ? (0.78, 1.0) : (0.93, 1.05), duracion: rapido ? 0.45 : 2.6)
        latir(nucleo, de: 0.7, a: 1, escala: (0.92, 1.06), duracion: rapido ? 0.3 : 1.7)
        latir(robot, de: 0.86, a: 1, escala: (0.98, 1.02), duracion: rapido ? 0.3 : 2.2)
        parpadear(cada: rapido ? 1.6 : 4.5)
        girar(plasma, vuelta: rapido ? 2.2 : 11)
        orbita.animar(vuelta: rapido ? 1.4 : 5.5)
        hud.animar(vuelta: rapido ? 1.2 : 7)
        onda(cada: rapido ? 0.9 : 3.2)
    }

    private func latir(_ capa: CALayer, de: Float, a: Float, escala: (CGFloat, CGFloat), duracion: Double) {
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = de
        o.toValue = a
        let s = CABasicAnimation(keyPath: "transform.scale")
        s.fromValue = escala.0
        s.toValue = escala.1
        let g = CAAnimationGroup()
        g.animations = [o, s]
        g.duration = duracion
        g.autoreverses = true
        g.repeatCount = .infinity
        g.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        capa.add(g, forKey: "latido")
    }

    private func parpadear(cada: Double) {
        let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
        let cierre = 0.13 / cada
        a.values = [1, 1, 0.12, 1, 1]
        a.keyTimes = [0, NSNumber(value: 1 - cierre * 2), NSNumber(value: 1 - cierre), 1, 1]
        a.duration = cada
        a.repeatCount = .infinity
        ojos.add(a, forKey: "parpadeo")
    }

    private func girar(_ capa: CALayer, vuelta: Double) {
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        a.toValue = -2 * Double.pi
        a.duration = vuelta
        a.repeatCount = .infinity
        capa.add(a, forKey: "giro")
    }

    private func onda(cada: Double) {
        let lado = bounds.width
        let maxima = min(2.0, (lado / 2 - 2) / (d / 2))
        let s = CABasicAnimation(keyPath: "transform.scale")
        s.fromValue = 1
        s.toValue = maxima
        let o = CAKeyframeAnimation(keyPath: "opacity")
        o.values = [0.75, 0.35, 0]
        o.keyTimes = [0, 0.45, 1]
        let w = CABasicAnimation(keyPath: "lineWidth")
        w.fromValue = pulso.lineWidth * 1.6
        w.toValue = pulso.lineWidth * 0.4
        let g = CAAnimationGroup()
        g.animations = [s, o, w]
        g.duration = cada * 0.6
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let ciclo = CAAnimationGroup()
        ciclo.animations = [g]
        ciclo.duration = cada
        ciclo.repeatCount = .infinity
        pulso.add(ciclo, forKey: "onda")
    }

    // Solo el círculo (más un margen) recibe clics; el resto del halo deja pasar el mouse.
    override func hitTest(_ punto: NSPoint) -> NSView? {
        let local = convert(punto, from: superview)
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        return hypot(local.x - c.x, local.y - c.y) <= d / 2 + 6 ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        let margen = max(0, (bounds.width - d) / 2 - 6)
        addTrackingArea(NSTrackingArea(rect: bounds.insetBy(dx: margen, dy: margen),
                                       options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { escalarEsfera(1.07) }
    override func mouseExited(with event: NSEvent) { escalarEsfera(1.0) }

    private func escalarEsfera(_ f: CGFloat) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        cuerpo.transform = CATransform3DMakeScale(f, f, 1)
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { alMenu?(event); return }
        puntoInicio = NSEvent.mouseLocation
        origenInicio = window?.frame.origin ?? .zero
        arrastrando = false
    }

    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        let dx = p.x - puntoInicio.x, dy = p.y - puntoInicio.y
        if !arrastrando && hypot(dx, dy) < 4 { return }
        arrastrando = true
        window?.setFrameOrigin(NSPoint(x: origenInicio.x + dx, y: origenInicio.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return }
        if arrastrando { alSoltar?() } else { alTocar?() }
        arrastrando = false
    }

    override func rightMouseDown(with event: NSEvent) { alMenu?(event) }
}

// MARK: - App

final class Orbe: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var ventana: NSPanel!
    var vista: VistaOrbe!
    var reloj: Timer?
    var procesos: [ProcesoRC] = []
    var sesionOrbeViva = false          // tmux tiene la sesión "orbe-rc"
    var esperandoDesde: Date?           // encendiendo…
    var arranquesAutomaticos: [Date] = []
    var habiaAlguno = false
    let alIniciarSesion = CommandLine.arguments.contains("--al-iniciar-sesion")

    func applicationDidFinishLaunching(_ n: Notification) {
        ajustes.register(defaults: [Pref.encenderAlIniciar: true, Pref.reencender: false, Pref.siempreEncima: false])
        try? FileManager.default.createDirectory(atPath: DIR_SOPORTE, withIntermediateDirectories: true)
        escribirConfigTmux()

        vista = VistaOrbe()
        vista.alTocar = { [weak self] in self?.tocado() }
        vista.alMenu = { [weak self] e in self?.mostrarMenu(e) }
        vista.alSoltar = { [weak self] in self?.guardarPosicion() }

        ventana = NSPanel(contentRect: vista.frame, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        ventana.isOpaque = false
        ventana.backgroundColor = .clear
        ventana.hasShadow = false
        ventana.contentView = vista
        ventana.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ventana.hidesOnDeactivate = false
        ventana.isReleasedWhenClosed = false
        aplicarNivel()
        colocar()
        ventana.orderFrontRegardless()

        sesionOrbeViva = tmux(["has-session", "-t", SESION_TMUX]).estado == 0
        anotar("Orbe abierto\(alIniciarSesion ? " al iniciar sesión" : "")\(SIMULAR ? " (simulando apagado)" : "")")
        revisar()
        habiaAlguno = !procesos.isEmpty

        reloj = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in self?.revisar() }
        reloj?.tolerance = 0.5

        if alIniciarSesion && ajustes.bool(forKey: Pref.encenderAlIniciar) {
            // Deja unos segundos para que haya red antes de encender.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self = self else { return }
                self.revisar()
                if self.procesos.isEmpty { self.encender(motivo: "al iniciar sesión") }
            }
        }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.colocar() }
    }

    // MARK: Posición y nivel

    func aplicarNivel() {
        if ajustes.bool(forKey: Pref.siempreEncima) {
            ventana.level = .floating
        } else {
            // Justo encima de los íconos del escritorio: vive "en el escritorio", detrás de las ventanas.
            ventana.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        }
    }

    func colocar() {
        let pantalla = NSScreen.main ?? NSScreen.screens[0]
        var origen: NSPoint
        if ajustes.object(forKey: Pref.x) != nil {
            origen = NSPoint(x: ajustes.double(forKey: Pref.x), y: ajustes.double(forKey: Pref.y))
        } else {
            let v = pantalla.visibleFrame
            origen = NSPoint(x: v.maxX - VistaOrbe.lado - 24, y: v.minY + 24)
        }
        let centro = NSPoint(x: origen.x + VistaOrbe.lado / 2, y: origen.y + VistaOrbe.lado / 2)
        if !NSScreen.screens.contains(where: { $0.frame.contains(centro) }) {
            let v = pantalla.visibleFrame
            origen = NSPoint(x: v.maxX - VistaOrbe.lado - 24, y: v.minY + 24)
        }
        ventana.setFrameOrigin(origen)
    }

    func guardarPosicion() {
        ajustes.set(Double(ventana.frame.origin.x), forKey: Pref.x)
        ajustes.set(Double(ventana.frame.origin.y), forKey: Pref.y)
    }

    // MARK: Estado

    func revisar() {
        procesos = procesosRemoteControl()
        let hayDelOrbe = procesos.contains { $0.delOrbe }

        // Si la sesión del orbe existía y su claude ya no está, guarda por qué se cayó y limpia.
        if sesionOrbeViva && !hayDelOrbe && esperandoDesde == nil {
            revisarSesionMuerta()
        }

        if let desde = esperandoDesde {
            if hayDelOrbe {
                esperandoDesde = nil
                anotar("remote-control encendido en \(corta(carpetaTrabajo()))")
            } else if revisarSesionMuerta() {
                esperandoDesde = nil
                anotar("remote-control no arrancó; detalle en \(corta(ULTIMA_CAIDA))")
                let texto = (try? String(contentsOfFile: ULTIMA_CAIDA, encoding: .utf8)) ?? ""
                let ultimas = texto.split(separator: "\n").suffix(8).joined(separator: "\n")
                vista.poner(.apagado)
                alerta("remote-control no arrancó", ultimas.isEmpty ? "Revisa \(corta(ULTIMA_CAIDA))" : ultimas)
            } else if Date().timeIntervalSince(desde) > 30 {
                esperandoDesde = nil
                anotar("remote-control no apareció en 30 s")
            }
        }

        let hayAlguno = !procesos.isEmpty
        if habiaAlguno && !hayAlguno {
            anotar("Se apagó remote-control (no queda ninguno)")
            if ajustes.bool(forKey: Pref.reencender) { reencenderSolo() }
        }
        habiaAlguno = hayAlguno

        let nuevo: Estado = esperandoDesde != nil && !hayAlguno ? .encendiendo : (hayAlguno ? .encendido : .apagado)
        if nuevo != vista.estado { vista.poner(nuevo) }
        vista.toolTip = textoEstado()
    }

    /// Devuelve true si la sesión de tmux del orbe tenía el panel muerto (y la limpia).
    @discardableResult
    func revisarSesionMuerta() -> Bool {
        let r = tmux(["list-panes", "-t", SESION_TMUX, "-F", "#{pane_dead} #{pane_dead_status}"])
        if r.estado != 0 { sesionOrbeViva = false; return esperandoDesde != nil ? false : true }
        let partes = r.salida.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        guard partes.first == "1" else { return false }
        let codigo = partes.count > 1 ? String(partes[1]) : "?"
        let pantalla = tmux(["capture-pane", "-p", "-t", SESION_TMUX, "-S", "-200"]).salida
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let texto = "remote-control del orbe terminó (código \(codigo)) — \(f.string(from: Date()))\n\n"
            + pantalla.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        try? texto.write(toFile: ULTIMA_CAIDA, atomically: true, encoding: .utf8)
        tmux(["kill-session", "-t", SESION_TMUX])
        sesionOrbeViva = false
        anotar("remote-control del orbe terminó (código \(codigo))")
        return true
    }

    func textoEstado() -> String {
        if esperandoDesde != nil && procesos.isEmpty { return "Encendiendo remote-control…" }
        if procesos.isEmpty { return "remote-control apagado · toca para encender" }
        let n = procesos.count
        return "remote-control encendido" + (n > 1 ? " (\(n))" : "")
    }

    // MARK: Acciones

    func tocado() {
        revisar()
        if procesos.isEmpty && esperandoDesde == nil {
            encender(motivo: "tocado")
        } else if let e = NSApp.currentEvent {
            mostrarMenu(e)
        }
    }

    func encender(motivo: String) {
        guard esperandoDesde == nil else { return }
        if SIMULAR {
            anotar("[simulación] encendería remote-control en \(corta(carpetaTrabajo())) (\(motivo))")
            esperandoDesde = Date()
            vista.poner(.encendiendo)
            return
        }
        guard rutaTmux() != nil else {
            anotar("No se encontró tmux; instálalo con: brew install tmux")
            alerta("Falta tmux", "Instálalo con:  brew install tmux")
            return
        }
        let carpeta = carpetaTrabajo()
        guard FileManager.default.fileExists(atPath: carpeta) else {
            alerta("No existe la carpeta", carpeta)
            return
        }
        if !carpetaConfiable(carpeta) {
            anotar("\(corta(carpeta)) todavía no es carpeta confiable para Claude")
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Falta confiar en \(corta(carpeta))"
            a.informativeText = "Sin una terminal, remote-control no puede preguntarte si confías en la carpeta. "
                + "Ábrela una vez con Claude, responde que sí y sal con /exit. Luego toca el orbe otra vez."
            a.addButton(withTitle: "Abrir Claude en \(corta(carpeta))")
            a.addButton(withTitle: "Cancelar")
            if a.runModal() == .alertFirstButtonReturn {
                abrirEnTerminal("cd \"\(carpeta)\" && exec claude", nombre: "confiar-carpeta")
            }
            return
        }
        escribirConfigTmux()
        if tmux(["has-session", "-t", SESION_TMUX]).estado == 0 {
            revisarSesionMuerta()
            if tmux(["has-session", "-t", SESION_TMUX]).estado == 0 {
                anotar("La sesión del orbe ya existe; no se arranca otra")
                return
            }
        }
        // zsh -lic carga tu .zshrc igual que la app Terminal (PATH y lo que tengas configurado ahí).
        let comando = "/bin/zsh -lic 'exec claude remote-control'"
        let r = tmux(["new-session", "-d", "-s", SESION_TMUX, "-x", "160", "-y", "48", "-c", carpeta, comando],
                     capturar: false)
        if r.estado != 0 {
            anotar("tmux no pudo crear la sesión (código \(r.estado))")
            alerta("No se pudo encender", "tmux devolvió el código \(r.estado). Revisa \(corta(BITACORA)).")
            return
        }
        sesionOrbeViva = true
        esperandoDesde = Date()
        anotar("Encendiendo remote-control en \(corta(carpeta)) (\(motivo))")
        vista.poner(.encendiendo)
    }

    func reencenderSolo() {
        let ahora = Date()
        arranquesAutomaticos = arranquesAutomaticos.filter { ahora.timeIntervalSince($0) < 600 }
        if arranquesAutomaticos.count >= 3 {
            anotar("Se cayó 3 veces en 10 min; dejo de reencender solo hasta que lo toques")
            return
        }
        arranquesAutomaticos.append(ahora)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self = self else { return }
            self.revisar()
            if self.procesos.isEmpty { self.encender(motivo: "reencendido automático") }
        }
    }

    @objc func accionEncender() { encender(motivo: "menú") }

    @objc func accionApagar() {
        anotar("Apagando el remote-control del orbe (menú)")
        tmux(["kill-session", "-t", SESION_TMUX])
        sesionOrbeViva = false
        esperandoDesde = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.revisar() }
    }

    @objc func accionVerTerminal() {
        guard let t = rutaTmux() else { return }
        // Ctrl-b y luego d: suelta esa ventana sin apagar remote-control.
        abrirEnTerminal("exec \(t) -u -L \(SOCKET_TMUX) -f \"\(DIR_SOPORTE)/tmux.conf\" attach -t \(SESION_TMUX)",
                        nombre: "ver-remote-control")
    }

    /// Abre la app Terminal con un comando (vía un .command, así no hace falta permiso de Automatización).
    func abrirEnTerminal(_ comando: String, nombre: String) {
        let ruta = DIR_SOPORTE + "/\(nombre).command"
        try? "#!/bin/zsh -l\n\(comando)\n".write(toFile: ruta, atomically: true, encoding: .utf8)
        chmod(ruta, 0o755)
        NSWorkspace.shared.open([URL(fileURLWithPath: ruta)],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    @objc func accionAbrirWeb() { NSWorkspace.shared.open(URL(string: "https://claude.ai/code")!) }
    @objc func accionBitacora() { NSWorkspace.shared.open(URL(fileURLWithPath: BITACORA)) }
    @objc func accionUltimaCaida() { NSWorkspace.shared.open(URL(fileURLWithPath: ULTIMA_CAIDA)) }

    @objc func alternarEncima() {
        ajustes.set(!ajustes.bool(forKey: Pref.siempreEncima), forKey: Pref.siempreEncima)
        aplicarNivel()
        ventana.orderFrontRegardless()
    }

    @objc func alternarReencender() {
        ajustes.set(!ajustes.bool(forKey: Pref.reencender), forKey: Pref.reencender)
        arranquesAutomaticos = []
    }

    @objc func alternarEncenderAlIniciar() {
        ajustes.set(!ajustes.bool(forKey: Pref.encenderAlIniciar), forKey: Pref.encenderAlIniciar)
    }

    @objc func alternarAbrirAlIniciar() {
        let fm = FileManager.default
        if fm.fileExists(atPath: AGENTE) {
            try? fm.removeItem(atPath: AGENTE)
            anotar("Ya no se abre al iniciar sesión")
        } else {
            let app = Bundle.main.bundlePath
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
            \t<key>Label</key><string>io.github.davidiriza-lab.orbe</string>
            \t<key>ProgramArguments</key>
            \t<array><string>/usr/bin/open</string><string>-g</string><string>\(app)</string><string>--args</string><string>--al-iniciar-sesion</string></array>
            \t<key>RunAtLoad</key><true/>
            </dict>
            </plist>
            """
            try? plist.write(toFile: AGENTE, atomically: true, encoding: .utf8)
            anotar("Se abrirá al iniciar sesión")
        }
    }

    @objc func accionSalir() {
        anotar("Orbe cerrado (remote-control sigue como estaba)")
        NSApp.terminate(nil)
    }

    // MARK: Menú

    func mostrarMenu(_ evento: NSEvent) {
        revisar()
        let m = NSMenu()
        m.autoenablesItems = false
        func item(_ t: String, _ s: Selector?, activo: Bool = true, marcado: Bool = false) {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: "")
            i.target = self
            i.isEnabled = activo && s != nil
            i.state = marcado ? .on : .off
            m.addItem(i)
        }
        let delOrbe = procesos.contains { $0.delOrbe }
        item(textoEstado(), nil)
        for p in procesos {
            item("    \(corta(p.carpeta))\(p.delOrbe ? "  · del orbe" : "")", nil)
        }
        m.addItem(.separator())
        item(procesos.isEmpty ? "Encender en \(corta(carpetaTrabajo()))" : "Encender otro en \(corta(carpetaTrabajo()))",
             #selector(accionEncender), activo: !delOrbe && esperandoDesde == nil && !sesionOrbeViva)
        item("Apagar el del orbe", #selector(accionApagar), activo: sesionOrbeViva)
        item("Ver su terminal", #selector(accionVerTerminal), activo: sesionOrbeViva)
        item("Abrir claude.ai/code", #selector(accionAbrirWeb))
        m.addItem(.separator())
        item("Siempre encima de las ventanas", #selector(alternarEncima), marcado: ajustes.bool(forKey: Pref.siempreEncima))
        item("Reencender solo si se cae", #selector(alternarReencender), marcado: ajustes.bool(forKey: Pref.reencender))
        item("Encender al iniciar sesión", #selector(alternarEncenderAlIniciar),
             marcado: ajustes.bool(forKey: Pref.encenderAlIniciar))
        item("Abrir el orbe al iniciar sesión", #selector(alternarAbrirAlIniciar),
             marcado: FileManager.default.fileExists(atPath: AGENTE))
        m.addItem(.separator())
        item("Ver bitácora", #selector(accionBitacora))
        item("Ver la última caída", #selector(accionUltimaCaida), activo: FileManager.default.fileExists(atPath: ULTIMA_CAIDA))
        item("Salir del orbe (remote-control sigue)", #selector(accionSalir))
        NSMenu.popUpContextMenu(m, with: evento, for: vista)
    }

    // MARK: Utilidades

    func escribirConfigTmux() {
        let conf = """
        # La escribe Orbe. Servidor propio (tmux -L orbe), no toca otras sesiones de tmux.
        set -g remain-on-exit on
        set -g history-limit 10000
        set -g default-terminal "screen-256color"
        set -g mouse on
        set -g status-style "bg=colour208,fg=colour16"
        set -g status-left " orbe · remote-control "
        set -g status-left-length 40
        set -g status-right " Ctrl-b d = soltar sin apagar "
        set -g status-right-length 40
        """
        try? conf.write(toFile: DIR_SOPORTE + "/tmux.conf", atomically: true, encoding: .utf8)
    }

    func alerta(_ titulo: String, _ texto: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = titulo
        a.informativeText = texto
        a.runModal()
    }
}

// MARK: - Capturas (PNG) para el ícono y las pruebas

func dibujar(estado: Estado, lado: CGFloat, diametro: CGFloat, ruta: String) {
    let v = VistaOrbe(diametro: diametro, lado: lado)
    v.poner(estado, animar: false)
    let escala: CGFloat = 2
    let px = Int(lado * escala)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: escala, y: escala)
    v.layer!.render(in: ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ruta))
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--captura"), args.count > i + 1 {
    let e: Estado = args.count > i + 2 ? (args[i + 2] == "apagado" ? .apagado : args[i + 2] == "encendiendo" ? .encendiendo : .encendido) : .encendido
    dibujar(estado: e, lado: VistaOrbe.lado, diametro: VistaOrbe.diametro, ruta: args[i + 1])
    exit(0)
}
if args.contains("--listar") {
    for p in procesosRemoteControl() { print("\(p.pid)  \(corta(p.carpeta))\(p.delOrbe ? "  (del orbe)" : "")") }
    exit(0)
}
if let i = args.firstIndex(of: "--icono"), args.count > i + 1 {
    dibujar(estado: .encendido, lado: 512, diametro: 250, ruta: args[i + 1])
    exit(0)
}

// Una sola copia abierta.
let yaAbierta = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
    .contains { $0.processIdentifier != getpid() }
if yaAbierta && Bundle.main.bundleIdentifier != nil { exit(0) }

let app = NSApplication.shared
let delegado = Orbe()
app.delegate = delegado
app.setActivationPolicy(.accessory)
app.run()
