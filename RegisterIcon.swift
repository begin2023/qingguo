import AppKit

let app = URL(fileURLWithPath: CommandLine.arguments[1])
let installed = NSWorkspace.shared.icon(forFile: app.path)
guard let data = installed.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: data),
      let color = bitmap.colorAt(x: bitmap.pixelsWide / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB),
      color.redComponent > color.blueComponent,
      let tile = bitmap.colorAt(x: bitmap.pixelsWide / 4, y: bitmap.pixelsHigh * 3 / 4)?.usingColorSpace(.sRGB),
      tile.alphaComponent > 0.8, min(tile.redComponent, tile.greenComponent, tile.blueComponent) > 0.75 else {
    print("macOS 尚未刷新应用图标")
    exit(1)
}
