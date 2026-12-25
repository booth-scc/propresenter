// Render lyric font candidates side by side at real slide proportions (half scale).
//   osascript -l JavaScript font_preview.js OUT.png "PS-Name|Label" ...
ObjC.import('AppKit');

function run(argv) {
  var out = argv[0];
  var fonts = argv.slice(1).map(function (s) { var p = s.split('|'); return { ps: p[0], label: p[1] || p[0] }; });
  var cols = 3, pw = 960, ph = 540, gap = 12;
  var rows = Math.ceil(fonts.length / cols);
  var W = cols * pw + (cols + 1) * gap, H = rows * ph + (rows + 1) * gap;
  var sample = 'EVERY SUNDAY WE COME TOGETHER\nTO WORSHIP WITH ONE VOICE';

  var rep = $.NSBitmapImageRep.alloc.initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(
    null, W, H, 8, 4, true, false, $.NSDeviceRGBColorSpace, 0, 0);
  var ctx = $.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep);
  $.NSGraphicsContext.saveGraphicsState;
  $.NSGraphicsContext.setCurrentContext(ctx);

  $.NSColor.colorWithCalibratedWhiteAlpha(0.18, 1).setFill;
  $.NSRectFill($.NSMakeRect(0, 0, W, H));

  fonts.forEach(function (f, i) {
    var c = i % cols, r = Math.floor(i / cols);
    var x = gap + c * (pw + gap), y = H - (gap + (r + 1) * ph + r * gap);
    $.NSColor.blackColor.setFill;
    $.NSRectFill($.NSMakeRect(x, y, pw, ph));

    var font = $.NSFont.fontWithNameSize(f.ps, 27.5);
    var para = $.NSMutableParagraphStyle.alloc.init;
    para.alignment = 1; // NSTextAlignmentCenter on macOS
    var attrs = $.NSMutableDictionary.dictionary;
    attrs.setObjectForKey(font, $.NSFontAttributeName);
    attrs.setObjectForKey($.NSColor.whiteColor, $.NSForegroundColorAttributeName);
    attrs.setObjectForKey(para, $.NSParagraphStyleAttributeName);
    var s = $.NSString.alloc.initWithString(sample);
    var boxW = 864, boxH = 140;
    s.drawInRectWithAttributes($.NSMakeRect(x + (pw - boxW) / 2, y + (ph - boxH) / 2 - 10, boxW, boxH), attrs);

    var la = $.NSMutableDictionary.dictionary;
    la.setObjectForKey($.NSFont.systemFontOfSize(16), $.NSFontAttributeName);
    la.setObjectForKey($.NSColor.colorWithCalibratedWhiteAlpha(0.6, 1), $.NSForegroundColorAttributeName);
    $.NSString.alloc.initWithString((i + 1) + '. ' + f.label).drawAtPointWithAttributes($.NSMakePoint(x + 16, y + 14), la);
  });

  $.NSGraphicsContext.restoreGraphicsState;
  var png = rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $.NSDictionary.dictionary);
  png.writeToFileAtomically(out, true);
  return 'wrote ' + out;
}
