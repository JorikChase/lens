// Lens — floating glass frames over the live screen.
//
// One full-screen, click-through-where-empty overlay window. ScreenCaptureKit streams the display
// (this app excluded), Shaders.metal refracts it through rounded-box lenses and a painted height
// layer. Three looks: GLASS (Liquid-Glass-like, our shader), LIQUID (the original painted
// distortion), SYSTEM (Apple's own NSGlassEffectView for the frames, our shader for the paint).
//
// Build: ./build.sh        Run: ./Lens        Offline: ./Lens --still bg.png --out out.png
// Keys: see the HUD (H toggles it) or README.md.

#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <MetalKit/MetalKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <algorithm>
#include <cmath>
#include <iostream>
#include <string>
#include <vector>

// ============================================================ model

struct LensGPU {          // = struct Lens in Shaders.metal
  vector_float2 center;   // points, y down
  vector_float2 half_;
  float radius;
  float _pad;
};

struct Dab {              // = struct Dab in Shaders.metal
  vector_float2 p;
  float size;
  float intensity;
};

struct Stroke {
  std::vector<Dab> dabs;
  bool erase = false;
};

enum Mode { MODE_GLASS = 0, MODE_LIQUID = 1, MODE_SYSTEM = 2 };
static const char *kModeNames[] = {"GLASS", "LIQUID", "SYSTEM"};

struct Params {
  float thickness, bevel, slope, minLevel, maxLevel, ior, dispersion, frost, magnify, saturation,
      tint, rim, shadow, merge, paintGain, warp;
};

struct ParamInfo {
  const char *key;    // JSON key
  const char *label;  // HUD label
  float Params::*field;
  float lo, hi, step;
};

// The rows of the HUD panel, in order. slope / minLevel / maxLevel live on the gradient widget.
static const ParamInfo kParams[] = {
    {"thickness", "THICK", &Params::thickness, 0, 120, 1},
    {"bevel", "BEVEL", &Params::bevel, 1, 120, 1},
    {"ior", "IOR", &Params::ior, 1.0, 2.4, 0.01},
    {"dispersion", "DISP", &Params::dispersion, 0, 0.3, 0.005},
    {"frost", "FROST", &Params::frost, 0, 6, 0.1},
    {"magnify", "MAGNIFY", &Params::magnify, -0.3, 0.3, 0.005},
    {"saturation", "SAT", &Params::saturation, 0, 2.5, 0.02},
    {"tint", "TINT", &Params::tint, 0, 1, 0.02},
    {"rim", "RIM", &Params::rim, 0, 1.5, 0.02},
    {"shadow", "SHADOW", &Params::shadow, 0, 1, 0.02},
    {"merge", "MERGE", &Params::merge, 0, 120, 1},
    {"paintGain", "PAINT", &Params::paintGain, 0, 200, 1},
    {"warp", "WARP", &Params::warp, 0, 120, 1},
};
static const int kParamCount = sizeof(kParams) / sizeof(kParams[0]);
static const ParamInfo kCurveParams[] = {
    {"slope", "SLOPE", &Params::slope, 0.1, 10, 0.1},
    {"minLevel", "MIN", &Params::minLevel, 0, 1, 0.01},
    {"maxLevel", "MAX", &Params::maxLevel, 0, 1, 0.01},
};

static Params presetFor(Mode m) {
  switch (m) {
    case MODE_LIQUID:  // the February look: strong, unfrosted, no shadow
      return {34, 26, 0.7, 0, 1, 1.45, 0.08, 0, 0, 1.2, 0, 0.25, 0, 30, 70, 40};
    case MODE_SYSTEM:  // frames are Apple's; these only shape the paint layer
      return {18, 22, 1.0, 0, 1, 1.5, 0.03, 0.0, 0.04, 1.25, 0.5, 0.7, 0.0, 36, 40, 0};
    default:  // GLASS: close to macOS 26 Liquid Glass
      return {18, 22, 1.0, 0, 1, 1.5, 0.03, 1.2, 0.04, 1.25, 0.5, 0.7, 0.45, 36, 40, 0};
  }
}

struct Scene {
  std::vector<LensGPU> lenses;
  std::vector<Stroke> strokes;
  Params params[3] = {presetFor(MODE_GLASS), presetFor(MODE_LIQUID), presetFor(MODE_SYSTEM)};
  Mode mode = MODE_GLASS;
  Params &p() { return params[mode]; }
};

// Keep in the same order as `Uniforms` in Shaders.metal.
struct Uniforms {
  vector_float2 viewSize;
  float scale;
  int lensCount;
  float time, bevel, slope, minLevel, maxLevel, thickness, ior, dispersion, frost, magnify,
      saturation, tint, rim, shadow, merge, paintGain, backdropLevels, warp;
};

static LensGPU makeLens(float x0, float y0, float x1, float y1, float r) {
  LensGPU l;
  l.center = {(x0 + x1) * 0.5f, (y0 + y1) * 0.5f};
  l.half_ = {std::fabs(x1 - x0) * 0.5f, std::fabs(y1 - y0) * 0.5f};
  l.radius = r;
  l._pad = 0;
  return l;
}

// ------------------------------------------------------------ persistence (JSON)

static NSDictionary *sceneToJSON(Scene &s) {
  NSMutableArray *lenses = [NSMutableArray array];
  for (auto &l : s.lenses)
    [lenses addObject:@[ @(l.center.x), @(l.center.y), @(l.half_.x), @(l.half_.y), @(l.radius) ]];
  NSMutableArray *strokes = [NSMutableArray array];
  for (auto &st : s.strokes) {
    NSMutableArray *d = [NSMutableArray arrayWithCapacity:st.dabs.size() * 4];
    for (auto &b : st.dabs) {
      [d addObject:@(roundf(b.p.x * 10) / 10)];
      [d addObject:@(roundf(b.p.y * 10) / 10)];
      [d addObject:@(roundf(b.size * 10) / 10)];
      [d addObject:@(roundf(b.intensity * 100) / 100)];
    }
    [strokes addObject:@{@"erase" : @(st.erase), @"dabs" : d}];
  }
  NSMutableDictionary *params = [NSMutableDictionary dictionary];
  for (int m = 0; m < 3; m++) {
    NSMutableDictionary *pm = [NSMutableDictionary dictionary];
    for (auto &pi : kParams) pm[@(pi.key)] = @(s.params[m].*pi.field);
    for (auto &pi : kCurveParams) pm[@(pi.key)] = @(s.params[m].*pi.field);
    params[@(kModeNames[m])] = pm;
  }
  return @{@"version" : @2, @"mode" : @(kModeNames[s.mode]), @"params" : params,
           @"lenses" : lenses, @"strokes" : strokes};
}

static void sceneFromJSON(Scene &s, NSDictionary *j) {
  if (![j isKindOfClass:NSDictionary.class]) return;
  NSString *mode = j[@"mode"];
  for (int m = 0; m < 3; m++)
    if ([mode isEqualToString:@(kModeNames[m])]) s.mode = (Mode)m;
  NSDictionary *params = j[@"params"];
  for (int m = 0; m < 3; m++) {
    NSDictionary *pm = params[@(kModeNames[m])];
    if (!pm) continue;
    for (auto &pi : kParams)
      if (pm[@(pi.key)]) s.params[m].*pi.field = [pm[@(pi.key)] floatValue];
    for (auto &pi : kCurveParams)
      if (pm[@(pi.key)]) s.params[m].*pi.field = [pm[@(pi.key)] floatValue];
  }
  if ([j[@"lenses"] isKindOfClass:NSArray.class]) {
    s.lenses.clear();
    for (NSArray *a in j[@"lenses"]) {
      if (a.count < 5) continue;
      LensGPU l;
      l.center = {[a[0] floatValue], [a[1] floatValue]};
      l.half_ = {[a[2] floatValue], [a[3] floatValue]};
      l.radius = [a[4] floatValue];
      l._pad = 0;
      s.lenses.push_back(l);
    }
  }
  if ([j[@"strokes"] isKindOfClass:NSArray.class]) {
    s.strokes.clear();
    for (NSDictionary *st in j[@"strokes"]) {
      Stroke k;
      k.erase = [st[@"erase"] boolValue];
      NSArray *d = st[@"dabs"];
      for (NSUInteger i = 0; i + 3 < d.count; i += 4)
        k.dabs.push_back({{[d[i] floatValue], [d[i + 1] floatValue]}, [d[i + 2] floatValue],
                          [d[i + 3] floatValue]});
      if (!k.dabs.empty()) s.strokes.push_back(k);
    }
  }
}

static NSString *stateDir() {
  NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Lens"];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  return dir;
}
static NSString *statePath() { return [stateDir() stringByAppendingPathComponent:@"state.json"]; }

static bool saveScene(Scene &s, NSString *path) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:sceneToJSON(s) options:0 error:nil];
  return data && [data writeToFile:path atomically:YES];
}
static bool loadScene(Scene &s, NSString *path) {
  NSData *data = [NSData dataWithContentsOfFile:path];
  if (!data) return false;
  id j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (!j) return false;
  sceneFromJSON(s, j);
  return true;
}

// ============================================================ renderer

// Owns the pipelines, the painted height layer and the mip-mapped backdrop. Shared by the live
// overlay and the offline --still mode, so what the harness renders is what the screen shows.
@interface LensRenderer : NSObject
@property(nonatomic, strong) id<MTLDevice> device;
@property(nonatomic, strong) id<MTLCommandQueue> queue;
@property(nonatomic, strong) id<MTLRenderPipelineState> glassPipe, dabPipe, erasePipe;
@property(nonatomic, strong) id<MTLTexture> paintTex, backdropTex, emptyTex;
@property(nonatomic, assign) size_t paintStroke, paintDab;  // how much of the scene is in paintTex
@property(nonatomic, assign) BOOL paintDirty;               // rebuild from scratch next frame
@property(nonatomic, assign) MTLPixelFormat targetFormat;
- (instancetype)initWithDevice:(id<MTLDevice>)d targetFormat:(MTLPixelFormat)f shaderPath:(NSString *)path;
- (void)encode:(id<MTLCommandBuffer>)cb
         scene:(Scene &)s
        screen:(id<MTLTexture>)screen
     newScreen:(BOOL)newScreen
        target:(MTLRenderPassDescriptor *)rpd
      viewSize:(CGSize)vs
         scale:(float)scale
    drawLenses:(BOOL)drawLenses;
@end

@implementation LensRenderer

- (instancetype)initWithDevice:(id<MTLDevice>)d targetFormat:(MTLPixelFormat)f shaderPath:(NSString *)path {
  if (!(self = [super init])) return nil;
  _device = d;
  _queue = [d newCommandQueue];
  _targetFormat = f;
  NSError *err = nil;
  NSString *src = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&err];
  if (!src) {
    std::cerr << "Lens: cannot read " << path.UTF8String << std::endl;
    return nil;
  }
  id<MTLLibrary> lib = [d newLibraryWithSource:src options:nil error:&err];
  if (!lib) {
    std::cerr << "Lens: shader compile failed: " << err.localizedDescription.UTF8String << std::endl;
    return nil;
  }

  MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
  pd.vertexFunction = [lib newFunctionWithName:@"vertex_main"];
  pd.fragmentFunction = [lib newFunctionWithName:@"fragment_main"];
  auto *ca = pd.colorAttachments[0];
  ca.pixelFormat = f;
  ca.blendingEnabled = YES;  // premultiplied over
  ca.sourceRGBBlendFactor = ca.sourceAlphaBlendFactor = MTLBlendFactorOne;
  ca.destinationRGBBlendFactor = ca.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
  _glassPipe = [d newRenderPipelineStateWithDescriptor:pd error:&err];

  MTLRenderPipelineDescriptor *bd = [MTLRenderPipelineDescriptor new];
  bd.vertexFunction = [lib newFunctionWithName:@"vertex_brush"];
  bd.fragmentFunction = [lib newFunctionWithName:@"fragment_brush"];
  auto *ba = bd.colorAttachments[0];
  ba.pixelFormat = MTLPixelFormatR16Float;
  ba.blendingEnabled = YES;
  ba.sourceRGBBlendFactor = ba.sourceAlphaBlendFactor = MTLBlendFactorOne;
  ba.destinationRGBBlendFactor = ba.destinationAlphaBlendFactor = MTLBlendFactorOne;
  _dabPipe = [d newRenderPipelineStateWithDescriptor:bd error:&err];
  ba.rgbBlendOperation = ba.alphaBlendOperation = MTLBlendOperationReverseSubtract;
  _erasePipe = [d newRenderPipelineStateWithDescriptor:bd error:&err];
  if (!_glassPipe || !_dabPipe || !_erasePipe) {
    std::cerr << "Lens: pipeline failed: " << err.localizedDescription.UTF8String << std::endl;
    return nil;
  }

  MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                 width:1 height:1 mipmapped:NO];
  _emptyTex = [d newTextureWithDescriptor:td];
  uint32_t z = 0;
  [_emptyTex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&z bytesPerRow:4];
  _paintDirty = YES;
  return self;
}

// The painted layer lives at one texel per point; strokes are drawn into it once, as they arrive.
- (void)encodePaint:(id<MTLCommandBuffer>)cb scene:(Scene &)s viewSize:(CGSize)vs {
  NSUInteger w = std::max<NSUInteger>(1, (NSUInteger)vs.width), h = std::max<NSUInteger>(1, (NSUInteger)vs.height);
  BOOL fresh = NO;
  if (!_paintTex || _paintTex.width != w || _paintTex.height != h) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR16Float
                                                                                   width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    _paintTex = [_device newTextureWithDescriptor:td];
    fresh = YES;
  }
  if (_paintDirty || fresh) {
    _paintStroke = 0;
    _paintDab = 0;
  }
  // Anything new?
  bool pending = _paintStroke < s.strokes.size() &&
                 (_paintStroke + 1 < s.strokes.size() || _paintDab < s.strokes[_paintStroke].dabs.size());
  if (!pending && !(_paintDirty || fresh)) return;

  MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
  rp.colorAttachments[0].texture = _paintTex;
  rp.colorAttachments[0].loadAction = (_paintDirty || fresh) ? MTLLoadActionClear : MTLLoadActionLoad;
  rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
  rp.colorAttachments[0].storeAction = MTLStoreActionStore;
  id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
  vector_float2 size = {(float)vs.width, (float)vs.height};
  float texScale = 1.0f;
  [enc setVertexBytes:&size length:sizeof(size) atIndex:1];
  [enc setVertexBytes:&texScale length:sizeof(texScale) atIndex:2];
  for (size_t i = _paintStroke; i < s.strokes.size(); i++) {
    const Stroke &st = s.strokes[i];
    size_t from = (i == _paintStroke) ? _paintDab : 0;
    if (from >= st.dabs.size()) continue;
    size_t n = st.dabs.size() - from;
    id<MTLBuffer> buf = [_device newBufferWithBytes:st.dabs.data() + from length:n * sizeof(Dab)
                                            options:MTLResourceStorageModeShared];
    [enc setRenderPipelineState:st.erase ? _erasePipe : _dabPipe];
    [enc setVertexBuffer:buf offset:0 atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:n];
  }
  [enc endEncoding];
  if (!s.strokes.empty()) {
    _paintStroke = s.strokes.size() - 1;
    _paintDab = s.strokes.back().dabs.size();
  }
  _paintDirty = NO;
}

// The frost reads a blurred backdrop from mip levels, so each new screen frame is copied into a
// mip-mapped texture and its chain regenerated.
- (void)prepareBackdrop:(id<MTLCommandBuffer>)cb screen:(id<MTLTexture>)src {
  if (!src) return;
  if (!_backdropTex || _backdropTex.width != src.width || _backdropTex.height != src.height ||
      _backdropTex.pixelFormat != src.pixelFormat) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:src.pixelFormat
                                                                                   width:src.width
                                                                                  height:src.height
                                                                               mipmapped:YES];
    td.usage = MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    _backdropTex = [_device newTextureWithDescriptor:td];
  }
  id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
  [blit copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
             sourceSize:MTLSizeMake(src.width, src.height, 1) toTexture:_backdropTex destinationSlice:0
       destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
  [blit generateMipmapsForTexture:_backdropTex];
  [blit endEncoding];
}

- (void)encode:(id<MTLCommandBuffer>)cb
         scene:(Scene &)s
        screen:(id<MTLTexture>)screen
     newScreen:(BOOL)newScreen
        target:(MTLRenderPassDescriptor *)rpd
      viewSize:(CGSize)vs
         scale:(float)scale
    drawLenses:(BOOL)drawLenses {
  [self encodePaint:cb scene:s viewSize:vs];
  if (newScreen || !_backdropTex) [self prepareBackdrop:cb screen:screen];

  id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
  Params &p = s.p();
  int count = drawLenses ? (int)s.lenses.size() : 0;
  Uniforms u = {{(float)vs.width, (float)vs.height}, scale, count, (float)CACurrentMediaTime(),
                p.bevel, p.slope, p.minLevel, p.maxLevel, p.thickness, p.ior, p.dispersion, p.frost,
                p.magnify, p.saturation, p.tint, p.rim, p.shadow, p.merge, p.paintGain,
                _backdropTex ? (float)_backdropTex.mipmapLevelCount : 1.0f, p.warp};
  [enc setRenderPipelineState:_glassPipe];
  [enc setFragmentTexture:_backdropTex ?: _emptyTex atIndex:0];
  [enc setFragmentTexture:_paintTex atIndex:1];
  [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
  LensGPU none = {};
  if (count > 0)
    [enc setFragmentBytes:s.lenses.data() length:count * sizeof(LensGPU) atIndex:1];
  else
    [enc setFragmentBytes:&none length:sizeof(none) atIndex:1];
  [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  [enc endEncoding];
}
@end

// ============================================================ screen capture

@interface ScreenStream : NSObject <SCStreamOutput, SCStreamDelegate>
@property(nonatomic, strong) SCStream *stream;
@property(atomic, assign) uint64_t frameID;
- (instancetype)initWithDevice:(id<MTLDevice>)d;
- (void)start;
- (id<MTLTexture>)latestFrame:(uint64_t *)frameID;
@end

@implementation ScreenStream {
  CVMetalTextureCacheRef _cache;
  CVMetalTextureRef _held;  // kept alive until the next frame replaces it
  id<MTLTexture> _tex;
  NSLock *_lock;
}
- (instancetype)initWithDevice:(id<MTLDevice>)d {
  if ((self = [super init])) {
    CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, d, nil, &_cache);
    _lock = [NSLock new];
  }
  return self;
}
- (void)start {
  [SCShareableContent getShareableContentExcludingDesktopWindows:NO
                                             onScreenWindowsOnly:YES
                                               completionHandler:^(SCShareableContent *content, NSError *error) {
    if (error) {
      std::cerr << "Lens: screen capture unavailable (" << error.localizedDescription.UTF8String
                << "). Grant Screen Recording to the app you launch Lens from." << std::endl;
      return;
    }
    CGDirectDisplayID mainID = CGMainDisplayID();
    SCDisplay *display = content.displays.firstObject;
    for (SCDisplay *d in content.displays)
      if (d.displayID == mainID) display = d;
    if (!display) return;
    // Exclude this whole process, so the lens never sees itself (no feedback through the glass).
    NSMutableArray *mine = [NSMutableArray array];
    for (SCRunningApplication *a in content.applications)
      if (a.processID == getpid()) [mine addObject:a];
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingApplications:mine
                                                      exceptingWindows:@[]];
    SCStreamConfiguration *cfg = [SCStreamConfiguration new];
    CGFloat scale = NSScreen.mainScreen.backingScaleFactor;  // capture at full pixel resolution
    cfg.width = (size_t)(display.width * scale);
    cfg.height = (size_t)(display.height * scale);
    cfg.minimumFrameInterval = CMTimeMake(1, 60);
    cfg.queueDepth = 5;
    cfg.pixelFormat = kCVPixelFormatType_32BGRA;
    cfg.showsCursor = YES;
    self.stream = [[SCStream alloc] initWithFilter:filter configuration:cfg delegate:self];
    [self.stream addStreamOutput:self type:SCStreamOutputTypeScreen
              sampleHandlerQueue:dispatch_queue_create("lens.capture", DISPATCH_QUEUE_SERIAL) error:nil];
    [self.stream startCaptureWithCompletionHandler:^(NSError *e) {
      if (e) std::cerr << "Lens: capture failed: " << e.localizedDescription.UTF8String << std::endl;
    }];
  }];
}
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sb ofType:(SCStreamOutputType)type {
  if (type != SCStreamOutputTypeScreen) return;
  // Frames that carry no new pixels (idle, blank) have no image buffer; skip them.
  CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sb);
  if (!pb) return;
  CVMetalTextureRef mtr = NULL;
  CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _cache, pb, nil, MTLPixelFormatBGRA8Unorm,
                                            CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), 0, &mtr);
  if (!mtr) return;
  [_lock lock];
  if (_held) CFRelease(_held);
  _held = mtr;
  _tex = CVMetalTextureGetTexture(mtr);
  self.frameID = self.frameID + 1;
  [_lock unlock];
}
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
  std::cerr << "Lens: capture stopped: " << error.localizedDescription.UTF8String << std::endl;
}
- (id<MTLTexture>)latestFrame:(uint64_t *)fid {
  [_lock lock];
  id<MTLTexture> t = _tex;
  *fid = self.frameID;
  [_lock unlock];
  return t;
}
@end

// ============================================================ HUD

enum InputMode { INPUT_EDIT, INPUT_PASS, INPUT_PAINT };

@interface HudView : NSView
@property(nonatomic, assign) Scene *scene;
@property(nonatomic, assign) InputMode input;
@property(nonatomic, assign) BOOL eraser;
@property(nonatomic, assign) int selected;  // panel row
@property(nonatomic, assign) float brushSize, brushIntensity;
@property(nonatomic, assign) NSRect gradientRect;
@property(nonatomic, copy) void (^onChange)(void);
@property(nonatomic, copy) NSString *flash;  // a one-line message, e.g. "saved"
@end

@implementation HudView {
  int _dragHandle;  // 0 none, 1 min, 2 slope, 3 max
}
- (NSView *)hitTest:(NSPoint)point {
  NSPoint p = [self convertPoint:point fromView:self.superview];
  return NSPointInRect(p, NSInsetRect(_gradientRect, -6, -6)) ? self : nil;
}
- (void)dragTo:(NSPoint)p {
  Params &pr = _scene->p();
  float y = std::clamp((float)((p.y - _gradientRect.origin.y) / _gradientRect.size.height), 0.0f, 1.0f);
  if (_dragHandle == 1) pr.minLevel = std::min(y, pr.maxLevel - 0.05f);
  if (_dragHandle == 3) pr.maxLevel = std::max(y, pr.minLevel + 0.05f);
  if (_dragHandle == 2) {
    // The middle handle sits at x = 0.5: value = min + (max - min) * 0.5^slope.
    float span = std::max(pr.maxLevel - pr.minLevel, 0.05f);
    float t = std::clamp((y - pr.minLevel) / span, 0.01f, 0.99f);
    pr.slope = std::clamp(logf(t) / logf(0.5f), 0.1f, 10.0f);
  }
  if (_onChange) _onChange();
}
- (void)mouseDown:(NSEvent *)e {
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  float rx = (p.x - _gradientRect.origin.x) / _gradientRect.size.width;
  _dragHandle = rx < 0.25 ? 1 : (rx > 0.75 ? 3 : 2);
  [self dragTo:p];
}
- (void)mouseDragged:(NSEvent *)e { [self dragTo:[self convertPoint:e.locationInWindow fromView:nil]]; }
- (void)mouseUp:(NSEvent *)e { _dragHandle = 0; }

- (void)drawRect:(NSRect)dirty {
  if (!_scene) return;
  Params &pr = _scene->p();
  NSFont *font = [NSFont fontWithName:@"Menlo-Bold" size:10];
  NSDictionary *white = @{NSFontAttributeName : font, NSForegroundColorAttributeName : NSColor.whiteColor};
  NSDictionary *black = @{NSFontAttributeName : font, NSForegroundColorAttributeName : NSColor.blackColor};
  NSColor *back = [NSColor colorWithWhite:0 alpha:0.55];
  const float x0 = 20, rowH = 16, keyH = 20;

  // --- key row (bottom) ---
  __block float x = x0;
  float y = 20;
  void (^key)(NSString *, BOOL) = ^(NSString *k, BOOL on) {
    float w = [k sizeWithAttributes:white].width + 12;
    NSRect r = NSMakeRect(x, y, w, keyH);
    [back set];
    NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
    if (on) {
      [NSColor.whiteColor set];
      NSRectFill(r);
    } else {
      [NSColor.whiteColor setStroke];
      [NSBezierPath strokeRect:NSInsetRect(r, 0.5, 0.5)];
    }
    [k drawAtPoint:NSMakePoint(x + 6, y + 4) withAttributes:on ? black : white];
    x += w + 6;
  };
  void (^label)(NSString *) = ^(NSString *t) {
    [t drawAtPoint:NSMakePoint(x, y + 4) withAttributes:white];
    x += [t sizeWithAttributes:white].width + 10;
  };

  key(@"TAB PASS", _input == INPUT_PASS);
  key(@"P PAINT", _input == INPUT_PAINT);
  if (_input == INPUT_PAINT) key(@"E ERASE", _eraser);
  key([NSString stringWithFormat:@"M %s", kModeNames[_scene->mode]], YES);
  key(@"⌫ DEL", NO);
  key(@"⌘D DUP", NO);
  key(@"⌘Z UNDO", NO);
  key(@"R RESET", NO);
  key(@"X CLEAR", NO);
  key(@"H HUD", NO);
  x += 8;

  // Height curve: min / slope / max on one gradient, dragged directly.
  float gw = 72;
  _gradientRect = NSMakeRect(x, y, gw, keyH);
  for (int i = 0; i < (int)gw; i++) {
    float t = i / gw;
    float v = pr.minLevel + (pr.maxLevel - pr.minLevel) * powf(t, pr.slope);
    [[NSColor colorWithWhite:v alpha:1] set];
    NSRectFill(NSMakeRect(x + i, y, 1, keyH));
  }
  float hx[3] = {x, x + gw * 0.5f, x + gw};
  float hv[3] = {pr.minLevel, pr.minLevel + (pr.maxLevel - pr.minLevel) * powf(0.5f, pr.slope), pr.maxLevel};
  for (int i = 0; i < 3; i++) {
    NSRect c = NSMakeRect(hx[i] - 4, y + keyH * hv[i] - 4, 8, 8);
    [NSColor.whiteColor set];
    [[NSBezierPath bezierPathWithOvalInRect:c] fill];
    [NSColor.blackColor setStroke];
    [[NSBezierPath bezierPathWithOvalInRect:c] stroke];
  }
  x += gw + 10;
  label([NSString stringWithFormat:@"SLOPE %.1f", pr.slope]);
  if (_input == INPUT_PAINT)
    label([NSString stringWithFormat:@"BRUSH %.0f  FLOW %.2f  (scroll / ⇧scroll)", _brushSize, _brushIntensity]);
  label([NSString stringWithFormat:@"LENSES %d", (int)_scene->lenses.size()]);
  if (_flash.length) label(_flash);

  // --- parameter panel (above), ↑↓ to choose, ←→ to change ---
  float py = y + keyH + 12;
  float barW = 90, labW = 64, valW = 44;
  for (int i = kParamCount - 1; i >= 0; i--) {
    const ParamInfo &pi = kParams[i];
    float v = pr.*pi.field;
    BOOL sel = (i == _selected);
    NSRect row = NSMakeRect(x0, py, labW + barW + valW + 16, rowH);
    [(sel ? NSColor.whiteColor : back) set];
    NSRectFillUsingOperation(row, NSCompositingOperationSourceOver);
    NSDictionary *a = sel ? black : white;
    [@(pi.label) drawAtPoint:NSMakePoint(x0 + 6, py + 2) withAttributes:a];
    NSRect bar = NSMakeRect(x0 + 6 + labW, py + 4, barW, rowH - 8);
    [(sel ? NSColor.blackColor : NSColor.whiteColor) setStroke];
    [NSBezierPath strokeRect:NSInsetRect(bar, 0.5, 0.5)];
    float t = std::clamp((v - pi.lo) / (pi.hi - pi.lo), 0.0f, 1.0f);
    [(sel ? NSColor.blackColor : NSColor.whiteColor) set];
    NSRectFill(NSMakeRect(bar.origin.x + 2, bar.origin.y + 2, (barW - 4) * t, bar.size.height - 4));
    NSString *val = pi.step < 0.1 ? [NSString stringWithFormat:@"%.3f", v] : [NSString stringWithFormat:@"%.1f", v];
    [val drawAtPoint:NSMakePoint(bar.origin.x + barW + 8, py + 2) withAttributes:a];
    py += rowH + 1;
  }
  // %s formats C strings in the system encoding (Mac Roman), which garbles "·" and "—": build the
  // line from NSString literals instead.
  NSString *inputName = _input == INPUT_EDIT ? @"EDIT — drag to draw a lens"
                        : _input == INPUT_PASS ? @"PASS — clicks reach the desktop"
                                               : (_eraser ? @"PAINT — erasing" : @"PAINT");
  NSString *title = [NSString stringWithFormat:@"%@ · %@", @(kModeNames[_scene->mode]), inputName];
  [title drawAtPoint:NSMakePoint(x0, py + 4) withAttributes:white];
  if (_scene->mode == MODE_SYSTEM)
    [@"frames: Apple glass · RADIUS, MERGE apply · FROST under 0.5 = clear, above = regular · paint: shader"
        drawAtPoint:NSMakePoint(x0, py + 18) withAttributes:white];
}
@end

// ============================================================ system glass (Apple's)

@interface PassThroughView : NSView
@end
@implementation PassThroughView
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
@end
@interface PassThroughContainer : NSGlassEffectContainerView
@end
@implementation PassThroughContainer
- (NSView *)hitTest:(NSPoint)p { return nil; }
@end

// ============================================================ the overlay view

enum Drag { DRAG_NONE, DRAG_MOVE, DRAG_RESIZE, DRAG_CREATE, DRAG_PAINT };
enum Edge { EDGE_L = 1, EDGE_R = 2, EDGE_T = 4, EDGE_B = 8 };

@interface LensView : MTKView <MTKViewDelegate>
@property(nonatomic, strong) LensRenderer *renderer;
@property(nonatomic, strong) ScreenStream *capture;
@property(nonatomic, strong) HudView *hud;
@property(nonatomic, strong) PassThroughContainer *glassBox;
@property(nonatomic, strong) PassThroughView *glassContent;
@property(nonatomic, strong) NSMutableArray<NSGlassEffectView *> *glassViews;
- (void)saveNow;
- (void)toggleInputFromHotkey;
@end

@implementation LensView {
  Scene _s;
  std::vector<std::pair<std::vector<LensGPU>, std::vector<Stroke>>> _undo;
  InputMode _input;
  BOOL _eraser, _tempEraser, _dirty;
  Drag _drag;
  int _active, _edges;
  NSPoint _start, _grabOffset;
  LensGPU _startLens;
  float _brushSize, _brushIntensity;
  int _selected;
  uint64_t _lastFrame;
  id _globalMove, _localMove;
  NSTimer *_saveTimer, *_flashTimer;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (instancetype)initWithFrame:(NSRect)r device:(id<MTLDevice>)d {
  if (!(self = [super initWithFrame:r device:d])) return nil;
  self.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
  self.clearColor = MTLClearColorMake(0, 0, 0, 0);
  self.layer.opaque = NO;
  self.delegate = self;
  self.preferredFramesPerSecond = 120;
  NSString *dir = [[NSString stringWithUTF8String:getenv("LENS_DIR") ?: "."] stringByStandardizingPath];
  _renderer = [[LensRenderer alloc] initWithDevice:d targetFormat:self.colorPixelFormat
                                        shaderPath:[dir stringByAppendingPathComponent:@"Shaders.metal"]];
  if (!_renderer) exit(1);
  _capture = [[ScreenStream alloc] initWithDevice:d];
  _brushSize = 60;
  _brushIntensity = 1.0;
  _active = -1;

  if (!loadScene(_s, statePath()))
    _s.lenses.push_back(makeLens(r.size.width * 0.5 - 180, r.size.height * 0.5 - 110,
                                 r.size.width * 0.5 + 180, r.size.height * 0.5 + 110, 36));

  // Apple's glass for SYSTEM mode: a container (so nearby frames merge) holding one view per lens.
  _glassBox = [[PassThroughContainer alloc] initWithFrame:self.bounds];
  _glassBox.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _glassContent = [[PassThroughView alloc] initWithFrame:self.bounds];
  _glassBox.contentView = _glassContent;
  _glassViews = [NSMutableArray array];
  [self addSubview:_glassBox];

  _hud = [[HudView alloc] initWithFrame:self.bounds];
  _hud.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _hud.scene = &_s;
  __unsafe_unretained LensView *me = self;
  _hud.onChange = ^{ [me markDirty]; };
  [self addSubview:_hud];

  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseMoved | NSTrackingActiveAlways |
                                                             NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
  // PASS mode: the window lets clicks through except over a lens. Mouse moves arrive either here
  // (local) or, while the window ignores the mouse, from the global monitor.
  _globalMove = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged
                                                       handler:^(NSEvent *e) { [me updatePassThrough]; }];
  _localMove = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved
                                                     handler:^NSEvent *(NSEvent *e) {
                                                       [me updatePassThrough];
                                                       return e;
                                                     }];
  [self syncHUD];
  return self;
}

- (void)startCapture { [_capture start]; }

// ------------------------------------------------------------ state helpers

- (void)markDirty {
  _dirty = YES;
  [self syncHUD];
  if (!_saveTimer)
    _saveTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:NO block:^(NSTimer *t) {
      self->_saveTimer = nil;
      [self saveNow];
    }];
}
- (void)saveNow {
  if (_dirty && saveScene(_s, statePath())) _dirty = NO;
}
- (void)pushUndo {
  _undo.push_back({_s.lenses, _s.strokes});
  if (_undo.size() > 40) _undo.erase(_undo.begin());
}
- (void)undo {
  if (_undo.empty()) return;
  _s.lenses = _undo.back().first;
  _s.strokes = _undo.back().second;
  _undo.pop_back();
  _renderer.paintDirty = YES;  // strokes may have changed: redraw the paint layer from the list
  _active = -1;
  [self flash:@"undo"];
  [self markDirty];
}
- (void)flash:(NSString *)msg {
  _hud.flash = msg;
  [_flashTimer invalidate];
  _flashTimer = [NSTimer scheduledTimerWithTimeInterval:1.2 repeats:NO block:^(NSTimer *t) {
    self->_hud.flash = nil;
    [self->_hud setNeedsDisplay:YES];
  }];
  [self syncHUD];
}
- (void)syncHUD {
  _hud.input = _input;
  _hud.eraser = _eraser;
  _hud.selected = _selected;
  _hud.brushSize = _brushSize;
  _hud.brushIntensity = _brushIntensity;
  [_hud setNeedsDisplay:YES];
}

- (NSRect)rectOf:(const LensGPU &)l {
  return NSMakeRect(l.center.x - l.half_.x, l.center.y - l.half_.y, l.half_.x * 2, l.half_.y * 2);
}
// Topmost lens under p (the last one drawn wins), or -1.
- (int)lensAt:(NSPoint)p {
  for (int i = (int)_s.lenses.size() - 1; i >= 0; i--)
    if (NSPointInRect(p, [self rectOf:_s.lenses[i]])) return i;
  return -1;
}
// Which edges of lens i are within reach of p (EDGE_* bits), checked topmost first.
- (int)edgesAt:(NSPoint)p lens:(int *)which {
  const float m = 8;
  for (int i = (int)_s.lenses.size() - 1; i >= 0; i--) {
    NSRect r = [self rectOf:_s.lenses[i]];
    if (!NSPointInRect(p, NSInsetRect(r, -m, -m))) continue;
    int e = 0;
    if (fabs(p.x - NSMinX(r)) < m) e |= EDGE_L;
    if (fabs(p.x - NSMaxX(r)) < m) e |= EDGE_R;
    if (fabs(p.y - NSMinY(r)) < m) e |= EDGE_T;
    if (fabs(p.y - NSMaxY(r)) < m) e |= EDGE_B;
    if (e) {
      *which = i;
      return e;
    }
  }
  return 0;
}

- (void)updatePassThrough {
  if (_input != INPUT_PASS || _drag != DRAG_NONE) {
    self.window.ignoresMouseEvents = NO;
    return;
  }
  NSPoint g = [NSEvent mouseLocation];
  NSPoint w = [self.window convertPointFromScreen:g];
  NSPoint p = [self convertPoint:w fromView:nil];
  int dummy;
  BOOL over = [self lensAt:p] >= 0 || [self edgesAt:p lens:&dummy] != 0;
  self.window.ignoresMouseEvents = !over;
}

- (void)setInput:(InputMode)m {
  _input = m;
  if (m != INPUT_PASS) self.window.ignoresMouseEvents = NO;
  [self updatePassThrough];
  [self updateCursorAt:[self convertPoint:[self.window mouseLocationOutsideOfEventStream] fromView:nil]];
  [self syncHUD];
}
- (void)toggleInputFromHotkey {
  [NSApp activateIgnoringOtherApps:YES];
  [self.window makeKeyAndOrderFront:nil];
  [self setInput:_input == INPUT_PASS ? INPUT_EDIT : INPUT_PASS];
}

// ------------------------------------------------------------ keys

- (void)adjustSelected:(float)dir fine:(BOOL)fine coarse:(BOOL)coarse {
  const ParamInfo &pi = kParams[_selected];
  float step = pi.step * (fine ? 0.2f : coarse ? 5.0f : 1.0f);
  float &v = _s.p().*pi.field;
  v = std::clamp(v + dir * step, pi.lo, pi.hi);
  [self markDirty];
}

- (void)keyDown:(NSEvent *)e {
  NSString *c = e.charactersIgnoringModifiers.lowercaseString;
  BOOL cmd = (e.modifierFlags & NSEventModifierFlagCommand) != 0;
  BOOL shift = (e.modifierFlags & NSEventModifierFlagShift) != 0;
  BOOL opt = (e.modifierFlags & NSEventModifierFlagOption) != 0;
  unsigned short k = e.keyCode;

  if (k == 48 || (cmd && [c isEqualToString:@"l"])) {  // TAB
    [self setInput:_input == INPUT_PASS ? INPUT_EDIT : INPUT_PASS];
  } else if (k == 53) {  // Esc: leave paint, else go to PASS
    [self setInput:_input == INPUT_PAINT ? INPUT_EDIT : INPUT_PASS];
  } else if (k == 126 || k == 125) {  // ↑ ↓ choose a parameter (the panel is drawn bottom-up)
    _selected = (_selected + (k == 125 ? 1 : -1) + kParamCount) % kParamCount;
    [self syncHUD];
  } else if (k == 123 || k == 124) {  // ← → change it (⌥ fine, ⇧ coarse)
    [self adjustSelected:(k == 124 ? 1 : -1) fine:opt coarse:shift];
  } else if (k == 51 || k == 117) {  // ⌫ / ⌦ delete the lens under the cursor (or the last touched)
    NSPoint p = [self convertPoint:[self.window mouseLocationOutsideOfEventStream] fromView:nil];
    int i = [self lensAt:p];
    if (i < 0) i = _active;
    if (i >= 0 && i < (int)_s.lenses.size()) {
      [self pushUndo];
      _s.lenses.erase(_s.lenses.begin() + i);
      _active = -1;
      [self markDirty];
    }
  } else if (cmd && [c isEqualToString:@"z"]) {
    [self undo];
  } else if (cmd && [c isEqualToString:@"d"]) {  // duplicate, offset
    NSPoint p = [self convertPoint:[self.window mouseLocationOutsideOfEventStream] fromView:nil];
    int i = [self lensAt:p];
    if (i < 0) i = _active;
    if (i >= 0 && i < (int)_s.lenses.size()) {
      [self pushUndo];
      LensGPU l = _s.lenses[i];
      l.center += (vector_float2){24, 24};
      _s.lenses.push_back(l);
      _active = (int)_s.lenses.size() - 1;
      [self markDirty];
    }
  } else if (cmd && [c isEqualToString:@"s"]) {
    _dirty = YES;
    [self saveNow];
    [self flash:@"saved"];
  } else if (cmd && [c isEqualToString:@"q"]) {
    [NSApp terminate:nil];
  } else if (cmd && ([c isEqualToString:@"="] || [c isEqualToString:@"-"])) {  // legacy: thickness
    _s.p().thickness = std::clamp(_s.p().thickness + ([c isEqualToString:@"="] ? 2.0f : -2.0f), 0.0f, 120.0f);
    [self markDirty];
  } else if (cmd && ([c isEqualToString:@"["] || [c isEqualToString:@"]"])) {  // legacy: slope
    _s.p().slope = std::clamp(_s.p().slope + ([c isEqualToString:@"]"] ? 0.1f : -0.1f), 0.1f, 10.0f);
    [self markDirty];
  } else if (shift && ([c isEqualToString:@"="] || [c isEqualToString:@"+"] || [c isEqualToString:@"-"] ||
                       [c isEqualToString:@"_"])) {  // legacy: bevel
    bool up = [c isEqualToString:@"="] || [c isEqualToString:@"+"];
    _s.p().bevel = std::clamp(_s.p().bevel + (up ? 1.0f : -1.0f), 1.0f, 120.0f);
    [self markDirty];
  } else if ([c isEqualToString:@"p"]) {
    [self setInput:_input == INPUT_PAINT ? INPUT_EDIT : INPUT_PAINT];
  } else if ([c isEqualToString:@"e"]) {
    _eraser = !_eraser;
    [self updateCursorAt:[self convertPoint:[self.window mouseLocationOutsideOfEventStream] fromView:nil]];
    [self syncHUD];
  } else if ([c isEqualToString:@"m"]) {
    _s.mode = (Mode)((_s.mode + 1) % 3);
    [self flash:[NSString stringWithFormat:@"look: %s", kModeNames[_s.mode]]];
    [self markDirty];
  } else if ([c isEqualToString:@"r"]) {
    _s.p() = presetFor(_s.mode);
    [self flash:@"look reset"];
    [self markDirty];
  } else if ([c isEqualToString:@"1"] || [c isEqualToString:@"2"] || [c isEqualToString:@"3"]) {
    _brushIntensity = [c isEqualToString:@"1"] ? 0.3 : [c isEqualToString:@"2"] ? 0.6 : 1.0;
    [self syncHUD];
  } else if ([c isEqualToString:@"x"]) {
    [self pushUndo];
    _s.lenses.clear();
    _s.strokes.clear();
    _renderer.paintDirty = YES;
    [self flash:@"cleared (⌘Z brings it back)"];
    [self markDirty];
  } else if ([c isEqualToString:@"h"]) {
    _hud.hidden = !_hud.hidden;
  } else {
    [super keyDown:e];
  }
}

// ------------------------------------------------------------ mouse

- (void)updateCursorAt:(NSPoint)p {
  if (_input == INPUT_PAINT) {
    [(_eraser ? NSCursor.disappearingItemCursor : NSCursor.crosshairCursor) set];
    return;
  }
  int i;
  int e = [self edgesAt:p lens:&i];
  if (e) {
    NSUInteger pos = 0;
    if (e & EDGE_T) pos |= NSCursorFrameResizePositionTop;  // flipped view: T = visual top
    if (e & EDGE_B) pos |= NSCursorFrameResizePositionBottom;
    if (e & EDGE_L) pos |= NSCursorFrameResizePositionLeft;
    if (e & EDGE_R) pos |= NSCursorFrameResizePositionRight;
    [[NSCursor frameResizeCursorFromPosition:(NSCursorFrameResizePosition)pos
                                inDirections:NSCursorFrameResizeDirectionsAll] set];
  } else if ([self lensAt:p] >= 0) {
    [(_drag == DRAG_MOVE ? NSCursor.closedHandCursor : NSCursor.openHandCursor) set];
  } else {
    [(_input == INPUT_EDIT ? NSCursor.crosshairCursor : NSCursor.arrowCursor) set];
  }
}
- (void)mouseMoved:(NSEvent *)e {
  [self updateCursorAt:[self convertPoint:e.locationInWindow fromView:nil]];
}

- (void)addDabAt:(NSPoint)p {
  Stroke &st = _s.strokes.back();
  Dab d = {{(float)p.x, (float)p.y}, _brushSize, _brushIntensity};
  if (!st.dabs.empty()) {  // fill the gap so fast strokes stay continuous
    Dab last = st.dabs.back();
    float dx = d.p.x - last.p.x, dy = d.p.y - last.p.y, dist = sqrtf(dx * dx + dy * dy);
    float spacing = std::max(1.0f, _brushSize * 0.12f);
    int n = (int)(dist / spacing);
    for (int k = 1; k <= n; k++) {
      float t = k * spacing / dist;
      st.dabs.push_back({{last.p.x + dx * t, last.p.y + dy * t}, _brushSize, _brushIntensity});
    }
    if (n == 0) return;
  } else {
    st.dabs.push_back(d);
  }
}
- (void)beginStrokeAt:(NSPoint)p erase:(BOOL)erase {
  [self pushUndo];
  Stroke st;
  st.erase = erase;
  _s.strokes.push_back(st);
  [self addDabAt:p];
  _drag = DRAG_PAINT;
}

- (void)mouseDown:(NSEvent *)e {
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  _start = p;
  if (_input == INPUT_PAINT) {
    [self beginStrokeAt:p erase:_eraser];
    return;
  }
  int i;
  int edges = [self edgesAt:p lens:&i];
  if (edges) {
    [self pushUndo];
    _drag = DRAG_RESIZE;
    _active = i;
    _edges = edges;
    _startLens = _s.lenses[i];
    return;
  }
  i = [self lensAt:p];
  if (i >= 0) {
    [self pushUndo];
    // Bring to front, keep the grab point under the cursor.
    LensGPU l = _s.lenses[i];
    _s.lenses.erase(_s.lenses.begin() + i);
    _s.lenses.push_back(l);
    _active = (int)_s.lenses.size() - 1;
    _drag = DRAG_MOVE;
    _grabOffset = NSMakePoint(l.center.x - p.x, l.center.y - p.y);
    [NSCursor.closedHandCursor set];
    return;
  }
  if (_input == INPUT_PASS) return;
  [self pushUndo];
  _s.lenses.push_back(makeLens(p.x, p.y, p.x, p.y, 28));
  _active = (int)_s.lenses.size() - 1;
  _drag = DRAG_CREATE;
}

- (void)mouseDragged:(NSEvent *)e {
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  if (_drag == DRAG_PAINT) {
    [self addDabAt:p];
    return;
  }
  if (_active < 0 || _active >= (int)_s.lenses.size()) return;
  LensGPU &l = _s.lenses[_active];
  if (_drag == DRAG_MOVE) {
    l.center = {(float)(p.x + _grabOffset.x), (float)(p.y + _grabOffset.y)};
  } else if (_drag == DRAG_CREATE) {
    float r = l.radius;
    l = makeLens(_start.x, _start.y, p.x, p.y, r);
  } else if (_drag == DRAG_RESIZE) {
    NSRect r0 = [self rectOf:_startLens];
    float x0 = NSMinX(r0), x1 = NSMaxX(r0), y0 = NSMinY(r0), y1 = NSMaxY(r0);
    float dx = p.x - _start.x, dy = p.y - _start.y, minS = 16;
    if (_edges & EDGE_L) x0 = std::min(x0 + dx, x1 - minS);
    if (_edges & EDGE_R) x1 = std::max(x1 + dx, x0 + minS);
    if (_edges & EDGE_T) y0 = std::min(y0 + dy, y1 - minS);
    if (_edges & EDGE_B) y1 = std::max(y1 + dy, y0 + minS);
    l = makeLens(x0, y0, x1, y1, _startLens.radius);
  }
  l.radius = std::min(l.radius, std::min(l.half_.x, l.half_.y));
}

- (void)mouseUp:(NSEvent *)e {
  if (_drag == DRAG_CREATE && _active >= 0 && _active < (int)_s.lenses.size()) {
    LensGPU &l = _s.lenses[_active];
    if (l.half_.x < 6 || l.half_.y < 6) {  // a click, not a drag: no lens
      _s.lenses.erase(_s.lenses.begin() + _active);
      _undo.pop_back();
      _active = -1;
    }
  }
  if (_drag != DRAG_NONE) [self markDirty];
  _drag = DRAG_NONE;
  [self updateCursorAt:[self convertPoint:e.locationInWindow fromView:nil]];
  [self updatePassThrough];
}

// Right-drag erases while painting.
- (void)rightMouseDown:(NSEvent *)e {
  if (_input != INPUT_PAINT) return;
  [self beginStrokeAt:[self convertPoint:e.locationInWindow fromView:nil] erase:YES];
  [NSCursor.disappearingItemCursor set];
}
- (void)rightMouseDragged:(NSEvent *)e {
  if (_drag == DRAG_PAINT) [self addDabAt:[self convertPoint:e.locationInWindow fromView:nil]];
}
- (void)rightMouseUp:(NSEvent *)e { [self mouseUp:e]; }

- (void)scrollWheel:(NSEvent *)e {
  float dy = e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1.0f : 8.0f);
  if (_input == INPUT_PAINT) {
    if (e.modifierFlags & NSEventModifierFlagShift)
      _brushIntensity = std::clamp(_brushIntensity - dy * 0.005f, 0.02f, 1.0f);
    else
      _brushSize = std::clamp(_brushSize - dy * 0.5f, 4.0f, 400.0f);
    [self syncHUD];
    return;
  }
  int i = [self lensAt:[self convertPoint:e.locationInWindow fromView:nil]];
  if (i >= 0) {  // corner radius
    LensGPU &l = _s.lenses[i];
    l.radius = std::clamp(l.radius + dy * 0.5f, 0.0f, std::min(l.half_.x, l.half_.y));
    [self markDirty];
  }
}

// ------------------------------------------------------------ drawing

- (void)syncSystemGlass {
  BOOL on = (_s.mode == MODE_SYSTEM);
  _glassBox.hidden = !on;
  if (!on) return;
  _glassBox.spacing = _s.p().merge;
  while (_glassViews.count < _s.lenses.size()) {
    NSGlassEffectView *g = [[NSGlassEffectView alloc] initWithFrame:NSZeroRect];
    [_glassContent addSubview:g];
    [_glassViews addObject:g];
  }
  while (_glassViews.count > _s.lenses.size()) {
    [_glassViews.lastObject removeFromSuperview];
    [_glassViews removeLastObject];
  }
  for (size_t i = 0; i < _s.lenses.size(); i++) {
    NSRect r = [self rectOf:_s.lenses[i]];
    NSGlassEffectView *g = _glassViews[i];
    if (!NSEqualRects(g.frame, r)) g.frame = r;
    if (g.cornerRadius != _s.lenses[i].radius) g.cornerRadius = _s.lenses[i].radius;
    // Regular glass came out as a dark frosted slab over the desktop (iori's screenshot,
    // 2026-11-06); Clear is the see-through variant. FROST picks between them.
    NSGlassEffectViewStyle st = _s.p().frost < 0.5f ? NSGlassEffectViewStyleClear : NSGlassEffectViewStyleRegular;
    if (g.style != st) g.style = st;
  }
}

- (void)drawInMTKView:(MTKView *)view {
  [self syncSystemGlass];
  MTLRenderPassDescriptor *rpd = view.currentRenderPassDescriptor;
  if (!rpd) return;
  uint64_t fid = 0;
  id<MTLTexture> screen = [_capture latestFrame:&fid];
  id<MTLCommandBuffer> cb = [_renderer.queue commandBuffer];
  [_renderer encode:cb
              scene:_s
             screen:screen
          newScreen:(fid != _lastFrame)
             target:rpd
           viewSize:self.bounds.size
              scale:(float)(self.drawableSize.width / self.bounds.size.width)
         drawLenses:(_s.mode != MODE_SYSTEM)];
  _lastFrame = fid;
  [cb presentDrawable:view.currentDrawable];
  [cb commit];
}
- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {
  _renderer.paintDirty = YES;
}
@end

// ============================================================ offline render (the harness)

static id<MTLTexture> loadImageTexture(id<MTLDevice> d, NSString *path, std::vector<uint8_t> &rgba, int &w, int &h) {
  CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], nil);
  if (!src) return nil;
  CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, nil);
  CFRelease(src);
  if (!img) return nil;
  w = (int)CGImageGetWidth(img);
  h = (int)CGImageGetHeight(img);
  rgba.assign((size_t)w * h * 4, 0);
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  CGContextRef ctx = CGBitmapContextCreate(rgba.data(), w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast);
  CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img);
  CGContextRelease(ctx);
  CGColorSpaceRelease(cs);
  CGImageRelease(img);
  MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:w height:h mipmapped:NO];
  id<MTLTexture> t = [d newTextureWithDescriptor:td];
  [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:rgba.data() bytesPerRow:w * 4];
  return t;
}

static bool writePNG(NSString *path, const uint8_t *rgba, int w, int h) {
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  CGContextRef ctx = CGBitmapContextCreate((void *)rgba, w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast);
  CGImageRef img = CGBitmapContextCreateImage(ctx);
  CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],
                                                              (__bridge CFStringRef)UTTypePNG.identifier, 1, nil);
  CGImageDestinationAddImage(dst, img, nil);
  bool ok = CGImageDestinationFinalize(dst);
  CFRelease(dst);
  CGImageRelease(img);
  CGContextRelease(ctx);
  CGColorSpaceRelease(cs);
  return ok;
}

// A fixed scene for the harness: three frames (two close enough to merge) and one painted stroke.
static void demoScene(Scene &s, float W, float H) {
  s.lenses.clear();
  s.strokes.clear();
  s.lenses.push_back(makeLens(W * 0.08, H * 0.18, W * 0.42, H * 0.58, 40));
  s.lenses.push_back(makeLens(W * 0.43, H * 0.22, W * 0.60, H * 0.46, 70));
  s.lenses.push_back(makeLens(W * 0.70, H * 0.12, W * 0.92, H * 0.40, 18));
  Stroke st;
  for (int i = 0; i <= 400; i++) {
    float t = i / 400.0f;
    float x = W * (0.12 + 0.78 * t), y = H * (0.78 + 0.08 * sinf(t * 12.0f));
    st.dabs.push_back({{x, y}, 46, 1.0});
  }
  s.strokes.push_back(st);
}

static int runStill(int argc, const char **argv) {
  NSString *in = nil, *out = @"out.png", *state = nil, *shaders = @"Shaders.metal";
  NSString *mode = nil;
  float scale = 2;
  int bench = 0;
  std::vector<std::pair<std::string, float>> sets;
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i];
    auto next = [&]() { return i + 1 < argc ? [NSString stringWithUTF8String:argv[++i]] : @""; };
    if (a == "--still") in = next();
    else if (a == "--out") out = next();
    else if (a == "--state") state = next();
    else if (a == "--mode") mode = next().uppercaseString;
    else if (a == "--scale") scale = next().floatValue;
    else if (a == "--shaders") shaders = next();
    else if (a == "--bench") bench = next().intValue;
    else if (a == "--set") {
      NSString *kv = next();
      NSArray *parts = [kv componentsSeparatedByString:@"="];
      if (parts.count == 2) sets.push_back({[parts[0] UTF8String], [parts[1] floatValue]});
    }
  }
  id<MTLDevice> d = MTLCreateSystemDefaultDevice();
  std::vector<uint8_t> bg;
  int w = 0, h = 0;
  id<MTLTexture> screen = loadImageTexture(d, in, bg, w, h);
  if (!screen) {
    std::cerr << "Lens --still: cannot read " << (in ? in.UTF8String : "(none)") << std::endl;
    return 1;
  }
  CGSize vs = CGSizeMake(w / scale, h / scale);
  Scene s;
  if (state) {
    if (!loadScene(s, state)) std::cerr << "Lens --still: cannot read state " << state.UTF8String << std::endl;
  } else {
    demoScene(s, vs.width, vs.height);
  }
  if (mode)
    for (int m = 0; m < 3; m++)
      if ([mode isEqualToString:@(kModeNames[m])]) s.mode = (Mode)m;
  for (auto &kv : sets) {
    for (auto &pi : kParams)
      if (kv.first == pi.key) s.p().*pi.field = kv.second;
    for (auto &pi : kCurveParams)
      if (kv.first == pi.key) s.p().*pi.field = kv.second;
  }
  if (s.mode == MODE_SYSTEM) std::cerr << "Lens --still: SYSTEM frames are Apple's and only render live; drawing paint only." << std::endl;

  LensRenderer *r = [[LensRenderer alloc] initWithDevice:d targetFormat:MTLPixelFormatRGBA8Unorm shaderPath:shaders];
  if (!r) return 1;
  MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:w height:h mipmapped:NO];
  td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
  td.storageMode = MTLStorageModeShared;
  id<MTLTexture> target = [d newTextureWithDescriptor:td];
  MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
  rpd.colorAttachments[0].texture = target;
  rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
  rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
  rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

  id<MTLCommandBuffer> cb = [r.queue commandBuffer];
  CFTimeInterval t0 = CACurrentMediaTime();
  [r encode:cb scene:s screen:screen newScreen:YES target:rpd viewSize:vs scale:scale
      drawLenses:(s.mode != MODE_SYSTEM)];
  [cb commit];
  [cb waitUntilCompleted];
  double gpuMs = (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
  (void)t0;
  // --bench N: steady-state cost of one live frame (a new screen frame each time: mips + glass).
  if (bench > 0) {
    std::vector<double> ms;
    for (int k = 0; k < bench; k++) {
      id<MTLCommandBuffer> b = [r.queue commandBuffer];
      [r encode:b scene:s screen:screen newScreen:YES target:rpd viewSize:vs scale:scale
          drawLenses:(s.mode != MODE_SYSTEM)];
      [b commit];
      [b waitUntilCompleted];
      ms.push_back((b.GPUEndTime - b.GPUStartTime) * 1000.0);
    }
    std::sort(ms.begin(), ms.end());
    std::cout << "Lens --bench: " << bench << " frames, median " << ms[ms.size() / 2] << " ms, p90 "
              << ms[ms.size() * 9 / 10] << " ms (GPU, " << w << "x" << h << ")" << std::endl;
  }

  // Composite the premultiplied glass over the backdrop, as the window server does.
  std::vector<uint8_t> glass((size_t)w * h * 4);
  [target getBytes:glass.data() bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
  for (size_t i = 0; i < glass.size(); i += 4) {
    float a = glass[i + 3] / 255.0f;
    for (int c = 0; c < 3; c++) bg[i + c] = (uint8_t)std::min(255.0f, glass[i + c] + bg[i + c] * (1 - a));
  }
  if (!writePNG(out, bg.data(), w, h)) return 1;
  std::cout << "Lens --still: " << out.UTF8String << " " << w << "x" << h << " mode " << kModeNames[s.mode]
            << " gpu " << gpuMs << " ms" << std::endl;
  return 0;
}

// ============================================================ app

@interface LensWindow : NSWindow
@end
@implementation LensWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

static LensView *gView = nil;
static OSStatus hotkeyHandler(EventHandlerCallRef, EventRef, void *) {
  dispatch_async(dispatch_get_main_queue(), ^{ [gView toggleInputFromHotkey]; });
  return noErr;
}

@interface AppDelegate : NSObject <NSApplicationDelegate>
@property(strong) NSWindow *window;
@end
@implementation AppDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)n {
  // A minimal menu so ⌘Q works and the app reads as an app.
  NSMenu *bar = [NSMenu new];
  NSMenuItem *appItem = [NSMenuItem new];
  [bar addItem:appItem];
  NSMenu *appMenu = [NSMenu new];
  [appMenu addItemWithTitle:@"Quit Lens" action:@selector(terminate:) keyEquivalent:@"q"];
  appItem.submenu = appMenu;
  NSApp.mainMenu = bar;

  NSRect r = NSScreen.mainScreen.frame;
  _window = [[LensWindow alloc] initWithContentRect:r styleMask:NSWindowStyleMaskBorderless
                                            backing:NSBackingStoreBuffered defer:NO];
  _window.level = kCGStatusWindowLevel;
  _window.backgroundColor = NSColor.clearColor;
  _window.opaque = NO;
  _window.hasShadow = NO;
  _window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary |
                               NSWindowCollectionBehaviorFullScreenAuxiliary;
  gView = [[LensView alloc] initWithFrame:NSMakeRect(0, 0, r.size.width, r.size.height)
                                   device:MTLCreateSystemDefaultDevice()];
  _window.contentView = gView;
  [_window makeKeyAndOrderFront:nil];
  [_window makeFirstResponder:gView];
  [gView startCapture];  // after the window is on screen, so the capture filter sees it

  // ⌃⌥L from anywhere: bring Lens forward and flip EDIT ↔ PASS (no Accessibility permission needed).
  EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
  InstallApplicationEventHandler(&hotkeyHandler, 1, &spec, NULL, NULL);
  EventHotKeyRef ref;
  RegisterEventHotKey(kVK_ANSI_L, controlKey | optionKey, {'LENS', 1}, GetApplicationEventTarget(), 0, &ref);
}
- (void)applicationWillTerminate:(NSNotification *)n { [gView saveNow]; }
@end

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    for (int i = 1; i < argc; i++)
      if (std::string(argv[i]) == "--still") return runStill(argc, argv);
    NSApplication *app = NSApplication.sharedApplication;
    app.activationPolicy = NSApplicationActivationPolicyRegular;
    AppDelegate *delegate = [AppDelegate new];
    app.delegate = delegate;
    [app activateIgnoringOtherApps:YES];
    [app run];
  }
  return 0;
}
