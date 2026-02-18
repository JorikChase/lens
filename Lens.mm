#import <Cocoa/Cocoa.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>
#import <MetalKit/MetalKit.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <iostream>
#include <vector>

// --- Data Structures ---
struct LensData {
  vector_float2 position;
  vector_float2 size;
  float borderRadius;
  float _pad;
};

struct Stroke {
  std::vector<vector_float2> points;
  std::vector<float> intensities;
  std::vector<float> sizes;
  bool isEraser;
};

struct Uniforms {
  vector_float2 resolution;
  int lensCount;
  float time;
  float lensHeight;
  float edgeSoftness;
  float lensSlope;
  float minLevel;
  float maxLevel;
};

// --- Screen Capture Engine ---
@interface ScreenStreamEngine : NSObject <SCStreamOutput>
@property(atomic, strong) id<MTLTexture> currentFrame;
@property(nonatomic, assign) CVMetalTextureCacheRef textureCache;
@property(nonatomic, strong) id<MTLDevice> device;
@property(nonatomic, strong) SCStream *stream;
@property(nonatomic, assign) CGWindowID windowIDToExclude; // New Property

- (instancetype)initWithDevice:(id<MTLDevice>)device
                 excludeWindow:(CGWindowID)winID;
- (void)startStream;
@end

@implementation ScreenStreamEngine
- (instancetype)initWithDevice:(id<MTLDevice>)device
                 excludeWindow:(CGWindowID)winID {
  if (self = [super init]) {
    _device = device;
    _windowIDToExclude = winID;
    CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, _device, nil,
                              &_textureCache);
  }
  return self;
}
- (void)startStream {
  [SCShareableContent getShareableContentWithCompletionHandler:^(
                          SCShareableContent *content, NSError *error) {
    if (error) {
      std::cout << "SCK Error: " << error.localizedDescription.UTF8String
                << std::endl;
      return;
    }

    SCDisplay *display = content.displays.firstObject;
    if (!display)
      return;

    // --- ROBUST FIX: Exclude Specific Window by ID ---
    SCWindow *myWindow = nil;
    for (SCWindow *w in content.windows) {
      if (w.windowID == _windowIDToExclude) {
        myWindow = w;
        break;
      }
    }

    NSArray *excludedWindows = myWindow ? @[ myWindow ] : @[];
    if (!myWindow)
      std::cout << "Warning: Could not find own window to exclude!"
                << std::endl;

    SCContentFilter *filter =
        [[SCContentFilter alloc] initWithDisplay:display
                                excludingWindows:excludedWindows];

    SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
    config.width = display.width;
    config.height = display.height;
    config.minimumFrameInterval = CMTimeMake(1, 60);
    config.queueDepth = 5;
    config.pixelFormat = kCVPixelFormatType_32BGRA;
    config.showsCursor = YES;

    self.stream = [[SCStream alloc] initWithFilter:filter
                                     configuration:config
                                          delegate:nil];
    [self.stream addStreamOutput:self
                            type:SCStreamOutputTypeScreen
              sampleHandlerQueue:dispatch_get_main_queue()
                           error:nil];
    [self.stream startCaptureWithCompletionHandler:nil];
  }];
}

- (void)stream:(SCStream *)stream
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
                   ofType:(SCStreamOutputType)type {
  if (type != SCStreamOutputTypeScreen)
    return;

  CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sampleBuffer);
  if (!pb || !_textureCache)
    return;

  size_t w = CVPixelBufferGetWidth(pb);
  size_t h = CVPixelBufferGetHeight(pb);
  CVMetalTextureRef mtr = NULL;
  CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _textureCache,
                                            pb, nil, MTLPixelFormatBGRA8Unorm,
                                            w, h, 0, &mtr);
  if (mtr) {
    self.currentFrame = CVMetalTextureGetTexture(mtr);
    CFRelease(mtr);
  }
}
@end

// --- HUD Overlay ---
// --- HUD Overlay (Brutalist White) ---
@interface HudView : NSView
@property(nonatomic, assign) float lensHeight;
@property(nonatomic, assign) float softness;
@property(nonatomic, assign) float slope;
@property(nonatomic, assign) float brushSize;
@property(nonatomic, assign) float intensity;
@property(nonatomic, assign) int lensCount;
@property(nonatomic, assign) int activeLens;
@property(nonatomic, strong) NSString *mode;
@property(nonatomic, assign) BOOL isOverlay;

@property(nonatomic, assign) BOOL isCmd;
@property(nonatomic, assign) BOOL isShift;

// Interaction
@property(nonatomic, assign) NSRect gradientRect;
@property(nonatomic, assign) BOOL isDraggingSlope;
@property(nonatomic, assign) BOOL isDraggingMin;
@property(nonatomic, assign) BOOL isDraggingMax;
@property(nonatomic, copy) void (^onSlopeChange)(float newSlope);
@property(nonatomic, copy) void (^onMinChange)(float newMin);
@property(nonatomic, copy) void (^onMaxChange)(float newMax);

@property(nonatomic, assign) float minLevel;
@property(nonatomic, assign) float maxLevel;

- (void)updateWithMode:(NSString *)mode
            lensHeight:(float)height
              softness:(float)softness
                 slope:(float)slope
             brushSize:(float)brush
             intensity:(float)intensity
             lensCount:(int)count
              minLevel:(float)minL
              maxLevel:(float)maxL
            activeLens:(int)active
             isOverlay:(BOOL)overlay;
@end

@implementation HudView

- (instancetype)initWithFrame:(NSRect)frameRect {
  self = [super initWithFrame:frameRect];
  if (self) {
    self.wantsLayer = YES;
  }
  return self;
}

- (void)updateWithMode:(NSString *)mode
            lensHeight:(float)height
              softness:(float)softness
                 slope:(float)slope
             brushSize:(float)brush
             intensity:(float)intensity
             lensCount:(int)count
              minLevel:(float)minL
              maxLevel:(float)maxL
            activeLens:(int)active
             isOverlay:(BOOL)overlay {
  _mode = mode;
  _lensHeight = height;
  _softness = softness;
  _slope = slope;
  _brushSize = brush;
  _intensity = intensity;
  _lensCount = count;
  _minLevel = minL;
  _maxLevel = maxL;
  _activeLens = active;
  _isOverlay = overlay;

  // Check modifiers in real-time for immediate feedback
  NSEventModifierFlags flags = [NSEvent modifierFlags];
  _isCmd = (flags & NSEventModifierFlagCommand) != 0;
  _isShift = (flags & NSEventModifierFlagShift) != 0;

  _isShift = (flags & NSEventModifierFlagShift) != 0;

  [self setNeedsDisplay:YES];
}

// --- Interaction ---

- (NSView *)hitTest:(NSPoint)point {
  // Only capture events if they hit our interactive gradient
  NSPoint localPoint = [self convertPoint:point fromView:nil];
  if (NSPointInRect(localPoint, _gradientRect)) {
    return self;
  }
  // Otherwise, let the superview (LensView) handle it
  return nil;
}

- (void)updateMinFromPoint:(NSPoint)p {
  // Min handle at X=0, Y=minLevel
  // Normalized Y (0 at bottom, 1 at top)
  float normY = (p.y - _gradientRect.origin.y) / _gradientRect.size.height;
  normY = fmax(0.0, fmin(_maxLevel - 0.05, normY)); // Clamp and keep below max

  if (_onMinChange) {
    _onMinChange(normY);
  }
}

- (void)updateMaxFromPoint:(NSPoint)p {
  // Max handle at X=1, Y=maxLevel
  // Normalized Y
  float normY = (p.y - _gradientRect.origin.y) / _gradientRect.size.height;
  normY = fmax(_minLevel + 0.05, fmin(1.0, normY)); // Clamp and keep above min

  if (_onMaxChange) {
    _onMaxChange(normY);
  }
}

- (void)updateSlopeFromPoint:(NSPoint)p {
  // We control Y at X=0.5 (center of gradient)
  // Normalized Y (0 at bottom, 1 at top)
  float normY = (p.y - _gradientRect.origin.y) / _gradientRect.size.height;
  normY = fmax(0.01, fmin(0.99, normY)); // Clamp to avoid log(0)

  // y = pow(0.5, slope)
  // log(y) = slope * log(0.5)
  // slope = log(y) / log(0.5)

  float newSlope = log(normY) / log(0.5);
  newSlope = fmax(0.1, fmin(10.0, newSlope)); // Safety clamp

  if (_onSlopeChange) {
    _onSlopeChange(newSlope);
  }
}

- (void)mouseDown:(NSEvent *)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  if (!NSPointInRect(p, _gradientRect))
    return;

  // Decide which handle to grab based on X position
  float relX = (p.x - _gradientRect.origin.x) / _gradientRect.size.width;

  if (relX < 0.2) {
    _isDraggingMin = YES;
    [self updateMinFromPoint:p];
  } else if (relX > 0.8) {
    _isDraggingMax = YES;
    [self updateMaxFromPoint:p];
  } else {
    _isDraggingSlope = YES;
    [self updateSlopeFromPoint:p];
  }
}

- (void)mouseDragged:(NSEvent *)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];

  if (_isDraggingMin) {
    [self updateMinFromPoint:p];
  } else if (_isDraggingMax) {
    [self updateMaxFromPoint:p];
  } else if (_isDraggingSlope) {
    [self updateSlopeFromPoint:p];
  }
}

- (void)mouseUp:(NSEvent *)event {
  _isDraggingSlope = NO;
  _isDraggingMin = NO;
  _isDraggingMax = NO;
}

- (void)drawRect:(NSRect)dirtyRect {
  [[NSColor clearColor] set];
  NSRectFill(dirtyRect);

  // Helpers
  NSDictionary *attrs = @{
    NSFontAttributeName : [NSFont fontWithName:@"Menlo-Bold" size:10],
    NSForegroundColorAttributeName : [NSColor whiteColor]
  };
  NSDictionary *attrsActive = @{
    NSFontAttributeName : [NSFont fontWithName:@"Menlo-Bold" size:10],
    NSForegroundColorAttributeName : [NSColor blackColor]
  };

  // Config
  float startX = 20.0;
  float startY = 20.0; // Bottom offset
  float padding = 8.0;
  float keyH = 20.0;

  // Draw Functions
  // Draw Functions
  __block float currentX = startX;
  float (^drawKey)(NSString *, BOOL) = ^float(NSString *key, BOOL active) {
    NSSize sz = [key sizeWithAttributes:attrs];
    float w = sz.width + 12.0;
    NSRect r = NSMakeRect(currentX, startY, w, keyH);

    if (active) {
      [[NSColor whiteColor] set];
      NSRectFill(r);
      [key drawAtPoint:NSMakePoint(currentX + 6, startY + 3)
          withAttributes:attrsActive];
    } else {
      [[NSColor whiteColor] setStroke];
      NSBezierPath *p = [NSBezierPath bezierPathWithRect:r];
      [p setLineWidth:1.0];
      [p stroke];
      [key drawAtPoint:NSMakePoint(currentX + 6, startY + 3)
          withAttributes:attrs];
    }

    currentX += w + padding;
    return w;
  };

  float (^drawLabel)(NSString *) = ^float(NSString *label) {
    NSSize sz = [label sizeWithAttributes:attrs];
    [label drawAtPoint:NSMakePoint(currentX, startY + 3) withAttributes:attrs];
    currentX += sz.width + padding;
    return sz.width;
  };

  void (^drawSection)(float) = ^(float space) {
    currentX += space;
  };

  void (^drawSlopeGradient)(float) = ^(float slopeVal) {
    float w = 60.0;
    float h = 20.0;
    float y = startY;
    NSRect r = NSMakeRect(currentX, y, w, h);
    _gradientRect = r; // Store for hit testing

    // Draw gradient strip 1px at a time
    for (int i = 0; i < (int)w; i++) {
      float t = (float)i / w;
      // Visual feedback of the transfer function:
      // output = pow(t, slope) scaled by min/max
      float val = powf(t, slopeVal);
      val = _minLevel * (1.0 - val) +
            _maxLevel * val; // Lerp? No, it's (max-min)*val + min
      val = _minLevel + (_maxLevel - _minLevel) * powf(t, slopeVal);

      [[NSColor colorWithWhite:val alpha:1.0] set];
      NSRectFill(NSMakeRect(currentX + i, y, 1.0, h));
    }

    // Draw Handles (White Circles)
    float handleR = 4.0;

    // Start Handle (X=0, Y=minLevel)
    // Note: Y is drawn from bottom-up in our calculation (0 is black/bottom),
    // but screen Y might differ. Let's consistency check.
    // If y is top-left in generic view, but we usually draw localized.
    // Let's assume y is "top" of the rect in flipped coordinates?
    // Actually NSView is usually Cartesian (0,0 bottom-left) unless isFlipped
    // is YES. HudView is standard. But normalized Y in interaction was (p.y -
    // rect.y)/h. So 0 is bottom, 1 is top.

    // Start Handle at x=0. Value = _minLevel.
    float startHandleY = y + h * _minLevel;
    NSRect startRect = NSMakeRect(currentX - handleR, startHandleY - handleR,
                                  handleR * 2, handleR * 2);
    [[NSColor whiteColor] set];
    [[NSBezierPath bezierPathWithOvalInRect:startRect] fill];
    [[NSColor blackColor] setStroke];
    [[NSBezierPath bezierPathWithOvalInRect:startRect] stroke];

    // End Handle at x=1. Value = _maxLevel.
    float endHandleY = y + h * _maxLevel;
    NSRect endRect = NSMakeRect(currentX + w - handleR, endHandleY - handleR,
                                handleR * 2, handleR * 2);
    [[NSColor whiteColor] set];
    [[NSBezierPath bezierPathWithOvalInRect:endRect] fill];
    [[NSColor blackColor] setStroke];
    [[NSBezierPath bezierPathWithOvalInRect:endRect] stroke];

    // Middle Handle at x=0.5.
    // Value = min + (max - min) * pow(0.5, slope)
    float midVal = _minLevel + (_maxLevel - _minLevel) * powf(0.5, slopeVal);
    float handleX = currentX + w * 0.5;
    float handleY = y + h * midVal;

    NSRect midRect = NSMakeRect(handleX - handleR, handleY - handleR,
                                handleR * 2, handleR * 2);

    [[NSColor whiteColor] set];
    [[NSBezierPath bezierPathWithOvalInRect:midRect] fill];
    [[NSColor blackColor] setStroke];
    [[NSBezierPath bezierPathWithOvalInRect:midRect] stroke];

    currentX += w + padding;
  };

  // Helper for drawing bars/sliders
  void (^drawBar)(NSString *, float, float, float) =
      ^(NSString *label, float value, float minV, float maxV) {
        // Draw Label
        NSSize labelSz = [label sizeWithAttributes:attrs];
        [label drawAtPoint:NSMakePoint(currentX, startY + 3)
            withAttributes:attrs];
        currentX += labelSz.width + 4.0;

        // Draw Bar Background
        float barW = 60.0;
        float barH = 14.0;
        float y = startY + 3;
        NSRect barRect = NSMakeRect(currentX, y, barW, barH);

        [[NSColor whiteColor] setStroke];
        NSBezierPath *frame = [NSBezierPath bezierPathWithRect:barRect];
        [frame setLineWidth:1.0];
        [frame stroke];

        // Draw Active Fill
        float norm = (value - minV) / (maxV - minV);
        norm = fmax(0.0, fmin(1.0, norm));

        if (norm > 0) {
          NSRect fillRect =
              NSMakeRect(currentX + 2, y + 2, (barW - 4) * norm, barH - 4);
          [[NSColor whiteColor] setFill];
          [NSBezierPath fillRect:fillRect];
        }

        // Display Value text overlay (optional, or just rely on visuals)
        // For now, let's keep it clean

        currentX += barW + padding;
      };

  // --- RENDER TOOLBAR ---

  // 1. MODES
  BOOL pActive =
      [_mode isEqualToString:@"PAINT"] || [_mode isEqualToString:@"ERASER"];
  // BOOL eActive = [_mode isEqualToString:@"ERASER"]; // Removed E as requested

  drawKey(@"TAB", _isOverlay); // TAB tracks Overlay interaction
  drawKey(@"P", pActive);      // P tracks Paint mode
  // drawKey(@"E", eActive);   // Removed E keycap
  drawKey(@"X", NO); // Clear is momentary

  drawSection(15);

  // 2. PARAMS
  drawKey(@"CMD +/-", _isCmd); // Highlight if CMD is held
  drawLabel([NSString stringWithFormat:@"H:%.1f", _lensHeight]);

  drawSection(10);

  drawKey(@"CMD []", _isCmd); // Highlight if CMD is held
  drawLabel([NSString stringWithFormat:@"S:%.1f", _slope]);
  drawSlopeGradient(_slope);

  drawSection(10);

  drawKey(@"SHIFT +/-", _isShift); // Highlight if SHIFT is held
  drawLabel([NSString stringWithFormat:@"E:%.3f", _softness]); // Edge Softness

  drawSection(15);

  // 3. TOOL STATUS
  if (pActive) {
    if (_isShift) {
      drawLabel(@"SHIFT: STRENGTH");
    } else {
      drawLabel(@"SCROLL: SIZE");
    }
    drawSection(5);

    // Brush Size Bar (0.01 to 0.3)
    drawBar(@"SZ", _brushSize, 0.01, 0.3);

    // Intensity Bar (0.0 to 1.0)
    drawBar(@"INT", _intensity, 0.0, 1.0);

    drawSection(15);
  }

  // 4. STATS
  drawKey(@"H", YES); // Toggle is always available
  drawSection(10);
  drawLabel([NSString stringWithFormat:@"LENSES: %d", _lensCount]);
  if (_activeLens >= 0) {
    drawLabel([NSString stringWithFormat:@"ACT: %d", _activeLens]);
  }
}

@end

// --- Interaction & Rendering ---
enum InteractionState { IDLE, MOVING, RESIZING, CREATING, PAINTING };
enum ResizeHandle { NONE, N, S, E, W, NE, NW, SE, SW };

@interface LensView : MTKView <MTKViewDelegate>
@property(nonatomic, strong) id<MTLCommandQueue> commandQueue;
@property(nonatomic, strong) id<MTLRenderPipelineState> pipelineState;
@property(nonatomic, strong) id<MTLRenderPipelineState> strokePipelineState;
@property(nonatomic, strong) id<MTLRenderPipelineState> eraserPipelineState;
@property(nonatomic, assign) std::vector<LensData> lenses;
@property(nonatomic, assign) std::vector<Stroke> strokes;
@property(nonatomic, assign) std::vector<vector_float2> currentStrokePoints;
@property(nonatomic, assign) std::vector<float> currentStrokeIntensities;
@property(nonatomic, assign) std::vector<float> currentStrokeSizes;
@property(nonatomic, assign) float activeIntensity;
@property(nonatomic, assign) float currentBrushSize;
@property(nonatomic, strong) id<MTLTexture> heightMapTexture;
@property(nonatomic, strong) MTLRenderPassDescriptor *heightMapPassDescriptor;
@property(nonatomic, strong) ScreenStreamEngine *streamEngine;
@property(nonatomic, strong) id<MTLTexture> placeholderTexture;

@property(nonatomic, assign) InteractionState state;
@property(nonatomic, assign) int activeLensIndex;
@property(nonatomic, assign) ResizeHandle activeHandle;
@property(nonatomic, assign) NSPoint startPoint;
@property(nonatomic, assign) BOOL isOverlayMode;
@property(nonatomic, assign) BOOL isEraserMode;
@property(nonatomic, assign) BOOL tempEraserToggle;
@property(nonatomic, strong) NSTimer *mousePollTimer;
@property(nonatomic, assign) float globalLensHeight;
@property(nonatomic, assign) float globalEdgeSoftness;
@property(nonatomic, assign) float globalLensSlope;
@property(nonatomic, assign) float globalMinLevel;
@property(nonatomic, assign) float globalMaxLevel;
@property(nonatomic, strong) HudView *hudView;
@property(nonatomic, assign) BOOL showHUD;
@end

@implementation LensView

- (instancetype)initWithFrame:(NSRect)frameRect
                       device:(id<MTLDevice>)device
                     windowID:(CGWindowID)winID {
  if ((self = [super initWithFrame:frameRect device:device])) {
    self.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
    self.clearColor = MTLClearColorMake(0, 0, 0, 0);
    self.layer.opaque = NO;

    self.delegate = self;
    self.commandQueue = [device newCommandQueue];

    // Initialize Parameters
    // Initialize Parameters
    _globalLensHeight = 10.0;
    _globalEdgeSoftness = 0.025;
    _globalLensSlope = 0.7;   // Default slope
    _globalMinLevel = 0.0;    // Default min level
    _globalMaxLevel = 1.0;    // Default max level
    _activeIntensity = 1.0;   // Default High
    _currentBrushSize = 0.05; // Default Brush Size (relative to height?)

    // Placeholder
    MTLTextureDescriptor *td = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                     width:1
                                    height:1
                                 mipmapped:NO];
    self.placeholderTexture = [device newTextureWithDescriptor:td];
    uint32_t p = 0x00000000; // Transparent
    [self.placeholderTexture replaceRegion:MTLRegionMake2D(0, 0, 1, 1)
                               mipmapLevel:0
                                 withBytes:&p
                               bytesPerRow:4];

    // Pass Window ID to Engine
    _streamEngine = [[ScreenStreamEngine alloc] initWithDevice:device
                                                 excludeWindow:winID];
    [_streamEngine startStream];

    // Shader
    NSError *err = nil;
    NSString *src = [NSString stringWithContentsOfFile:@"Shaders.metal"
                                              encoding:NSUTF8StringEncoding
                                                 error:&err];
    if (!src) {
      std::cout << "Error reading Shaders.metal: "
                << err.localizedDescription.UTF8String << std::endl;
    }
    id<MTLLibrary> lib = [device newLibraryWithSource:src
                                              options:nil
                                                error:&err];
    if (!lib) {
      std::cout << "Error compiling shaders: "
                << err.localizedDescription.UTF8String << std::endl;
    }
    MTLRenderPipelineDescriptor *pd =
        [[MTLRenderPipelineDescriptor alloc] init];
    pd.vertexFunction = [lib newFunctionWithName:@"vertex_main"];
    pd.fragmentFunction = [lib newFunctionWithName:@"fragment_main"];
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    pd.colorAttachments[0].blendingEnabled = YES;
    pd.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
    pd.colorAttachments[0].destinationRGBBlendFactor =
        MTLBlendFactorOneMinusSourceAlpha;
    self.pipelineState = [device newRenderPipelineStateWithDescriptor:pd
                                                                error:&err];

    // Stroke Pipeline (Soft Brush)
    MTLRenderPipelineDescriptor *spd =
        [[MTLRenderPipelineDescriptor alloc] init];
    spd.vertexFunction = [lib newFunctionWithName:@"vertex_brush"];
    spd.fragmentFunction = [lib newFunctionWithName:@"fragment_brush"];
    spd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;

    // Additive Blending for Height Accumulation
    spd.colorAttachments[0].blendingEnabled = YES;
    spd.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
    spd.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
    spd.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
    spd.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorSourceAlpha;
    spd.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOne;
    spd.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOne;

    self.strokePipelineState =
        [device newRenderPipelineStateWithDescriptor:spd error:&err];
    if (!self.strokePipelineState) {
      std::cout << "Error creating stroke pipeline: "
                << err.localizedDescription.UTF8String << std::endl;
    }

    // Eraser Pipeline (Reverse Subtract)
    MTLRenderPipelineDescriptor *epd = [spd copy];
    epd.colorAttachments[0].rgbBlendOperation =
        MTLBlendOperationReverseSubtract;
    epd.colorAttachments[0].alphaBlendOperation =
        MTLBlendOperationReverseSubtract;

    self.eraserPipelineState =
        [device newRenderPipelineStateWithDescriptor:epd error:&err];
    if (!self.eraserPipelineState) {
      std::cout << "Error creating eraser pipeline: "
                << err.localizedDescription.UTF8String << std::endl;
    }

    LensData l;
    l.position = (vector_float2){0.5, 0.5};
    l.size = (vector_float2){0.15, 0.15};
    l.borderRadius = 0.05;
    l._pad = 0.0;
    _lenses.push_back(l);
    NSTrackingArea *ta = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow |
                     NSTrackingInVisibleRect
               owner:self
            userInfo:nil];
    [self addTrackingArea:ta];

    _isOverlayMode = NO;
    _isEraserMode = NO;
    _tempEraserToggle = NO;
    _mousePollTimer =
        [NSTimer scheduledTimerWithTimeInterval:0.05
                                         target:self
                                       selector:@selector(pollMouse)
                                       userInfo:nil
                                        repeats:YES];

    // Initialize HUD
    _showHUD = YES;
    _hudView = [[HudView alloc] initWithFrame:frameRect];

    // Handle Slope Change
    __unsafe_unretained LensView *weakSelf = self;
    _hudView.onSlopeChange = ^(float newSlope) {
      LensView *strongSelf = weakSelf;
      if (strongSelf) {
        strongSelf->_globalLensSlope = newSlope;
        [strongSelf updateHUD];
        std::cout << "Slope changed: " << newSlope << std::endl;
      }
    };

    _hudView.onMinChange = ^(float newMin) {
      LensView *strongSelf = weakSelf;
      if (strongSelf) {
        strongSelf->_globalMinLevel = newMin;
        [strongSelf updateHUD];
        // std::cout << "Min Level changed: " << newMin << std::endl;
      }
    };

    _hudView.onMaxChange = ^(float newMax) {
      LensView *strongSelf = weakSelf;
      if (strongSelf) {
        strongSelf->_globalMaxLevel = newMax;
        [strongSelf updateHUD];
        // std::cout << "Max Level changed: " << newMax << std::endl;
      }
    };

    [self addSubview:_hudView];
    [self updateHUD];
  }
  return self;
}

- (BOOL)acceptsFirstResponder {
  return YES;
}

- (void)keyDown:(NSEvent *)event {
  // Debug: Print key code
  std::cout << "Key: " << event.keyCode
            << " Chars: " << [event.characters UTF8String] << std::endl;

  // Toggle on TAB (48) or Cmd+L
  bool isTab = (event.keyCode == 48);
  bool isCmd = (event.modifierFlags & NSEventModifierFlagCommand);
  bool isShift = (event.modifierFlags & NSEventModifierFlagShift);
  bool isL = [event.charactersIgnoringModifiers isEqualToString:@"l"];

  if (isTab || (isCmd && isL)) {
    // Toggle Overlay Mode (which enables interaction with lenses)
    _isOverlayMode = !_isOverlayMode;
    if (!_isOverlayMode) {

      // Force interaction back ON when exiting overlay mode
      [self.window setIgnoresMouseEvents:NO];
      [self.window makeKeyWindow];
    } else {
      // When entering overlay mode, immediately check if we should dismiss
      [self pollMouse];
    }
    std::cout << "Overlay Mode: " << (_isOverlayMode ? "ON" : "OFF")
              << std::endl;
  }
  // Lens Height: Cmd + / -
  else if (isCmd &&
           [event.characters isEqualToString:@"="]) { // + is usually = key
    _globalLensHeight += 1.0;
    std::cout << "Lens Height: " << _globalLensHeight << std::endl;
  } else if (isCmd && [event.characters isEqualToString:@"-"]) {
    _globalLensHeight = fmax(0.0, _globalLensHeight - 1.0);
    std::cout << "Lens Height: " << _globalLensHeight << std::endl;
  }
  // Edge Softness: Shift + / -
  else if (isShift && ([event.characters isEqualToString:@"="] ||
                       [event.characters isEqualToString:@"+"])) {
    _globalEdgeSoftness += 0.001;
    std::cout << "Edge Softness: " << _globalEdgeSoftness << std::endl;
  } else if (isShift && ([event.characters isEqualToString:@"-"] ||
                         [event.characters isEqualToString:@"_"])) {
    _globalEdgeSoftness = fmax(0.001, _globalEdgeSoftness - 0.001);
    std::cout << "Edge Softness: " << _globalEdgeSoftness << std::endl;
  }
  // Lens Slope: Cmd + [ / ]
  else if (isCmd && [event.characters isEqualToString:@"["]) {
    _globalLensSlope = fmax(0.1, _globalLensSlope - 0.1);
    std::cout << "Lens Slope: " << _globalLensSlope << std::endl;
  } else if (isCmd && [event.characters isEqualToString:@"]"]) {
    _globalLensSlope += 0.1;
    std::cout << "Lens Slope: " << _globalLensSlope << std::endl;
  }
  // Eraser Mode
  else if ([event.characters isEqualToString:@"e"]) {
    _isEraserMode = !_isEraserMode;
    std::cout << "Eraser Mode: " << (_isEraserMode ? "ON" : "OFF") << std::endl;
    // Optionally set cursor
    if (_state == PAINTING) {
      if (_isEraserMode)
        [[NSCursor disappearingItemCursor] set]; // Or custom
      else
        [[NSCursor crosshairCursor] set];
    }
  }
  // Painting Mode
  else if ([event.characters isEqualToString:@"p"]) {
    if (_state == PAINTING) {
      _state = IDLE;
      _isOverlayMode = YES;
      [self pollMouse];
      std::cout << "Painting Mode: OFF" << std::endl;
    } else {
      _state = PAINTING;
      _isOverlayMode =
          NO; // Disable overlay mode (force window to catch all events)
      [self.window setIgnoresMouseEvents:NO]; // Make sure we capture mouse
      [self.window makeKeyWindow];
      std::cout << "Painting Mode: ON" << std::endl;
      if (_isEraserMode)
        [[NSCursor disappearingItemCursor] set];
      else
        [[NSCursor crosshairCursor] set];
    }
  }
  // Intensity
  else if ([event.characters isEqualToString:@"1"]) {
    _activeIntensity = 0.3;
    std::cout << "Intensity: Low" << std::endl;
  } else if ([event.characters isEqualToString:@"2"]) {
    _activeIntensity = 0.6;
    std::cout << "Intensity: Medium" << std::endl;
  } else if ([event.characters isEqualToString:@"3"]) {
    _activeIntensity = 1.0;
    std::cout << "Intensity: High" << std::endl;
  }
  // Clear
  else if ([event.characters isEqualToString:@"x"]) {
    _strokes.clear();
    _lenses.clear();
    std::cout << "Cleared Strokes and Lenses" << std::endl;
  } else if ([event.characters isEqualToString:@"h"]) {
    _showHUD = !_showHUD;
    _hudView.hidden = !_showHUD;
    std::cout << "HUD Toggle: " << (_showHUD ? "ON" : "OFF") << std::endl;
  } else {
    [super keyDown:event];
  }
}

- (void)flagsChanged:(NSEvent *)event {
  [self updateHUD];
}

- (void)pollMouse {
  if (!_isOverlayMode) {
    // In Draw/Edit Mode, always interactive.
    [self.window setIgnoresMouseEvents:NO];
    return;
  }

  NSPoint globalLocation = [NSEvent mouseLocation];
  NSRect windowFrame = self.window.frame;

  // Convert global to local (checking if inside window frame first)
  if (!NSPointInRect(globalLocation, windowFrame)) {
    [self.window setIgnoresMouseEvents:YES];
    return;
  }

  // We need local point relative to view
  NSRect contentRect = [self.window contentRectForFrameRect:windowFrame];
  NSPoint localPoint = NSMakePoint(globalLocation.x - contentRect.origin.x,
                                   globalLocation.y - contentRect.origin.y);

  BOOL overLens = NO;
  for (int i = 0; i < _lenses.size(); i++) {
    if (NSPointInRect(localPoint, [self rectForLens:i])) {
      overLens = YES;
      break;
    }
  }

  // Mask logic: Only interact if over a lens OR if Painting
  if (_state == PAINTING) {
    [self.window setIgnoresMouseEvents:NO];
  } else {
    [self.window setIgnoresMouseEvents:!overLens];
  }
}

// Helpers

- (void)updateHUD {
  if (!_showHUD)
    return;

  NSString *modeStr = @"VIEW";
  if (_state == PAINTING) {
    modeStr = _isEraserMode ? @"ERASER" : @"PAINT";
  } else if (_state == CREATING) {
    modeStr = @"CREATING";
  } else if (_state == RESIZING) {
    modeStr = @"RESIZING";
  } else if (_state == MOVING) {
    modeStr = @"MOVING";
  }

  [_hudView updateWithMode:modeStr
                lensHeight:_globalLensHeight
                  softness:_globalEdgeSoftness
                     slope:_globalLensSlope
                 brushSize:_currentBrushSize
                 intensity:_activeIntensity
                 lensCount:(int)_lenses.size()
                  minLevel:_globalMinLevel
                  maxLevel:_globalMaxLevel
                activeLens:_activeLensIndex
                 isOverlay:_isOverlayMode];
}

- (vector_float2)uvFromPoint:(NSPoint)p {
  return (vector_float2){(float)(p.x / self.bounds.size.width),
                         (float)(1.0 - p.y / self.bounds.size.height)};
}
- (NSPoint)pointFromUV:(vector_float2)uv {
  return NSMakePoint(uv.x * self.bounds.size.width,
                     (1.0 - uv.y) * self.bounds.size.height);
}
- (NSRect)rectForLens:(int)index {
  if (index < 0 || index >= _lenses.size())
    return NSZeroRect;
  LensData l = _lenses[index];
  float h = self.bounds.size.height;
  float w = l.size.x * 2.0 * h;
  float ht = l.size.y * 2.0 * h;
  NSPoint c = [self pointFromUV:l.position];
  return NSMakeRect(c.x - w / 2, c.y - ht / 2, w, ht);
}
- (ResizeHandle)getHandleAt:(NSPoint)p forRect:(NSRect)r {
  float m = 20.0;

  // Hit zones
  bool left = p.x >= r.origin.x - m && p.x <= r.origin.x + m;
  bool right = p.x >= r.origin.x + r.size.width - m &&
               p.x <= r.origin.x + r.size.width + m;
  bool bot = p.y >= r.origin.y - m && p.y <= r.origin.y + m;
  bool top = p.y >= r.origin.y + r.size.height - m &&
             p.y <= r.origin.y + r.size.height + m;

  // Bounds checks for perpendicular axis
  bool inX = p.x >= r.origin.x && p.x <= r.origin.x + r.size.width;
  bool inY = p.y >= r.origin.y && p.y <= r.origin.y + r.size.height;

  if (top && left)
    return NW;
  if (top && right)
    return NE;
  if (bot && left)
    return SW;
  if (bot && right)
    return SE;

  // Cardinal edges must be within the lens bounds on the other axis
  if (top && inX)
    return N;
  if (bot && inX)
    return S;
  if (left && inY)
    return W;
  if (right && inY)
    return E;

  return NONE;
}

- (void)scrollWheel:(NSEvent *)event {
  if (_state == PAINTING) {
    float delta = event.scrollingDeltaY;

    // Check for Shift modifier for Intensity
    if (event.modifierFlags & NSEventModifierFlagShift) {
      // Adjust Strength/Intensity
      float sensitivity = 0.01;
      if (fabs(delta) < 0.001)
        return;

      _activeIntensity -= delta * sensitivity; // Inverted
      _activeIntensity = fmax(0.0, fmin(1.0, _activeIntensity));

      std::cout << "Brush Intensity: " << _activeIntensity << std::endl;
    } else {
      // Adjust Size
      float sensitivity = 0.001;
      if (fabs(delta) < 0.001)
        return;

      _currentBrushSize -= delta * sensitivity; // Inverted
      // Clamp to reasonable brush sizes
      _currentBrushSize = fmax(0.01, fmin(0.3, _currentBrushSize));

      std::cout << "Brush Size: " << _currentBrushSize << std::endl;
    }

    [self updateHUD];
    [_hudView display]; // Force immediate redraw for real-time feedback
    return;
  }

  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  // Find lens under mouse
  int target = -1;
  for (int i = 0; i < _lenses.size(); i++) {
    if (NSPointInRect(p, [self rectForLens:i])) {
      target = i;
      break;
    }
  }

  if (target != -1) {
    // Adjust radius
    float delta = event.scrollingDeltaY * 0.001;
    _lenses[target].borderRadius += delta;

    // Clamp to max 40px
    float h = self.bounds.size.height;
    float maxR = (h > 0) ? (40.0 / h) : 1.0;

    _lenses[target].borderRadius =
        fmax(0.001, fmin(maxR, _lenses[target].borderRadius));
  }

  [self updateHUD];
  [super scrollWheel:event];
}

- (void)mouseMoved:(NSEvent *)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  BOOL found = NO;
  for (int i = 0; i < _lenses.size(); i++) {
    NSRect r = [self rectForLens:i];
    ResizeHandle h = [self getHandleAt:p forRect:r];
    if (h != NONE) {
      found = YES;
      if (h == N || h == S)
        [[NSCursor resizeUpDownCursor] set];
      else if (h == E || h == W)
        [[NSCursor resizeLeftRightCursor] set];
      else
        [[NSCursor crosshairCursor] set];
      return;
    }
    if (NSPointInRect(p, r)) {
      [[NSCursor openHandCursor] set];
      found = YES;
      return;
    }
  }
  if (!found && _state != PAINTING)
    [[NSCursor arrowCursor] set];

  if (_state == PAINTING) {
    if (_isEraserMode)
      [[NSCursor disappearingItemCursor] set];
    else
      [[NSCursor crosshairCursor] set];
  }
}

- (void)mouseDown:(NSEvent *)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  _startPoint = p;

  // If we are painting, don't reset to IDLE and don't check for lens
  // interaction
  if (_state == PAINTING) {
    _currentStrokePoints.clear();
    _currentStrokePoints.push_back([self uvFromPoint:p]);
    return;
  }

  _state = IDLE;
  for (int i = 0; i < _lenses.size(); i++) {
    NSRect r = [self rectForLens:i];
    if ([self getHandleAt:p forRect:r] != NONE) {
      _state = RESIZING;
      _activeLensIndex = i;
      _activeHandle = [self getHandleAt:p forRect:r];
      return;
    }
  }
  for (int i = 0; i < _lenses.size(); i++) {
    if (NSPointInRect(p, [self rectForLens:i])) {
      _state = MOVING;
      _activeLensIndex = i;
      [[NSCursor closedHandCursor] set];
      return;
    }
  }

  if (_isOverlayMode) {
    // In Overlay Mode, do not create new lenses.
    // If we clicked here, it means we are over a lens (due to pollMouse
    // logic), so we allow moving/resizing, but fall through otherwise. But
    // just in case of race condition, block creation.
    return;
  }

  _state = CREATING;
  LensData l;
  l.position = [self uvFromPoint:p];
  l.size = (vector_float2){0.001, 0.001};
  l.borderRadius = 0.05;
  l._pad = 0.0;
  _lenses.push_back(l);
  _activeLensIndex = (int)_lenses.size() - 1;
  [self updateHUD];
}
- (void)mouseDragged:(NSEvent *)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  float h = self.bounds.size.height;
  if (_state == MOVING) {
    _lenses[_activeLensIndex].position = [self uvFromPoint:p];
  } else if (_state == CREATING) {
    float minX = fmin(_startPoint.x, p.x);
    float maxX = fmax(_startPoint.x, p.x);
    float minY = fmin(_startPoint.y, p.y);
    float maxY = fmax(_startPoint.y, p.y);
    _lenses[_activeLensIndex].position =
        [self uvFromPoint:NSMakePoint(minX + (maxX - minX) / 2,
                                      minY + (maxY - minY) / 2)];
    _lenses[_activeLensIndex].size = (vector_float2){
        (float)((maxX - minX) / h / 2.0), (float)((maxY - minY) / h / 2.0)};
  } else if (_state == RESIZING) {
    float dx = (p.x - _startPoint.x) / h;
    float dy = (p.y - _startPoint.y) /
               h; // Normalized delta (y is up in Cocoa view if not flipped,
                  // but down in UV? Need to check)
    // Actually, mouse location is bottom-left in Cocoa?
    // "The location of the mouse event in the window’s coordinate system."
    // MTKView is usually flipped? or standard?
    // uvFromPoint uses: (1.0 - p.y / height) so Y is inverted (0 at top).
    // Let's stick to the UV space logic.

    // UV Space Deltas
    vector_float2 startUV = [self uvFromPoint:_startPoint];
    vector_float2 currentUV = [self uvFromPoint:p];
    float dU = currentUV.x - startUV.x;
    float dV = currentUV.y - startUV.y;

    LensData *l = &_lenses[_activeLensIndex];
    float oldHalfW = l->size.x;
    float oldHalfH = l->size.y;

    // Calculate new bounds based on edges
    float left = l->position.x - oldHalfW;
    float right = l->position.x + oldHalfW;
    float top = l->position.y + oldHalfH; // UV y is 0 at top? Wait.
    // uvFromPoint: y = 1.0 - p.y/h. So y=1 is TOP? No.
    // p.y=0 -> y=1.0. So y=1 is BOTTOM of window?
    // Cocoa: (0,0) is bottom-left.
    // uvFromPoint: x=(px/w), y=(1 - py/h).
    // if py=0 (bottom), y=1.
    // if py=h (top), y=0.
    // So UV y=0 is TOP. UV y=1 is BOTTOM.
    float bottom = l->position.y - oldHalfH; // This would be "visually higher"
                                             // (smaller y) if y=0 is top?

    // Let's stick to: position is center. size is radius.
    // We want to move ONE edge.
    // If we move East (Right) edge:
    //   New Width = Old Width + Delta
    //   New Center = Old Left + New Width / 2

    // Let's work with the deltas directly on the center/size

    // Handles
    if (_activeHandle == E) {
      // Dragging Right Edge (Positive X) -> modifying Max X
      // dU is positive when moving right.
      float newRight = (l->position.x + l->size.x) + dU;
      float currentLeft = (l->position.x - l->size.x);
      float newWidth = newRight - currentLeft;
      if (newWidth < 0.02)
        newWidth = 0.02; // Min size

      l->size.x = newWidth / 2.0;
      l->position.x = currentLeft + l->size.x;
    } else if (_activeHandle == W) {
      // Dragging Left Edge -> modifying Min X
      float newLeft = (l->position.x - l->size.x) + dU;
      float currentRight = (l->position.x + l->size.x);
      float newWidth = currentRight - newLeft;
      if (newWidth < 0.02)
        newWidth = 0.02;

      l->size.x = newWidth / 2.0;
      l->position.x = currentRight - l->size.x;
    }

    // For Y, remember y=0 is Top.
    // Dragging "North" (Visual Top) means y DECREASING (closer to 0).
    // Dragging "South" (Visual Bottom) means y INCREASING.

    // "N" handle (Visual Top).
    if (_activeHandle == N) {
      // Dragging Top Edge.
      // dV is (newY - oldY). If we move UP (screen y increases), UV y
      // DECREASES. So dV is negative when moving up. We want top edge (Min
      // Y?) to move.

      // Wait, let's verify uvFromPoint again.
      // y = 1.0 - p.y / h.
      // If p.y increases (up), y decreases. Correct.

      float currentBottom =
          (l->position.y + l->size.y); // Max Y (visually bottom)
      float newTop = (l->position.y - l->size.y) + dV; // Min Y (visually top)

      float newHeight = currentBottom - newTop;
      if (newHeight < 0.02)
        newHeight = 0.02;

      l->size.y = newHeight / 2.0;
      l->position.y = currentBottom - l->size.y;
    } else if (_activeHandle == S) {
      // Dragging Bottom Edge.
      float currentTop = (l->position.y - l->size.y);
      float newBottom = (l->position.y + l->size.y) + dV;

      float newHeight = newBottom - currentTop;
      if (newHeight < 0.02)
        newHeight = 0.02;

      l->size.y = newHeight / 2.0;
      l->position.y = currentTop + l->size.y;
    }

    // Handle corners by combining?
    // The previous code had separate checks. Let's do them sequentially.
    // But we need to be careful not to double apply if we use 'else if'.
    // Actually, distinct handles (NE, NW) need both.

    // It's cleaner to separate X and Y logic.

    if (_activeHandle == NE || _activeHandle == SE) {
      // Acts like E
      float newRight = (l->position.x + l->size.x) + dU;
      float currentLeft = (l->position.x - l->size.x);
      float newWidth = newRight - currentLeft;
      if (newWidth < 0.02)
        newWidth = 0.02;
      l->size.x = newWidth / 2.0;
      l->position.x = currentLeft + l->size.x;
    }
    if (_activeHandle == NW || _activeHandle == SW) {
      // Acts like W
      float newLeft = (l->position.x - l->size.x) + dU;
      float currentRight = (l->position.x + l->size.x);
      float newWidth = currentRight - newLeft;
      if (newWidth < 0.02)
        newWidth = 0.02;
      l->size.x = newWidth / 2.0;
      l->position.x = currentRight - l->size.x;
    }

    if (_activeHandle == NW || _activeHandle == NE) {
      // Acts like N
      float currentBottom = (l->position.y + l->size.y);
      float newTop = (l->position.y - l->size.y) + dV;
      float newHeight = currentBottom - newTop;
      if (newHeight < 0.02)
        newHeight = 0.02;
      l->size.y = newHeight / 2.0;
      l->position.y = currentBottom - l->size.y;
    }
    if (_activeHandle == SW || _activeHandle == SE) {
      // Acts like S
      float currentTop = (l->position.y - l->size.y);
      float newBottom = (l->position.y + l->size.y) + dV;
      float newHeight = newBottom - currentTop;
      if (newHeight < 0.02)
        newHeight = 0.02;
      l->size.y = newHeight / 2.0;
      l->position.y = currentTop + l->size.y;
    }

    _startPoint = p;
  } else if (_state == PAINTING) {
    _currentStrokePoints.push_back([self uvFromPoint:p]);
    _currentStrokeIntensities.push_back(_activeIntensity);
    _currentStrokeSizes.push_back(_currentBrushSize);
  }
  [self updateHUD];
}
- (void)mouseUp:(NSEvent *)e {
  if (_state == PAINTING && !_currentStrokePoints.empty()) {
    Stroke s;
    s.points = _currentStrokePoints;
    s.intensities = _currentStrokeIntensities;
    s.sizes = _currentStrokeSizes;
    s.isEraser = _isEraserMode;
    _strokes.push_back(s);
    _currentStrokePoints.clear();
    _currentStrokeIntensities.clear();
    _currentStrokeSizes.clear();
    // Stay in PAINTING state
  } else {
    _state = IDLE;
    [[NSCursor arrowCursor] set];
  }
  [self updateHUD];
}

// --- Right Click Eraser ---
- (void)rightMouseDown:(NSEvent *)event {
  if (_state == PAINTING) {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _startPoint = p;

    _currentStrokePoints.clear();
    _currentStrokePoints.push_back([self uvFromPoint:p]);

    // If eraser is OFF, turn it ON temporarilly
    if (!_isEraserMode) {
      _isEraserMode = YES;
      _tempEraserToggle = YES;
    }
    [[NSCursor disappearingItemCursor] set];
  }
}

- (void)rightMouseDragged:(NSEvent *)event {
  if (_state == PAINTING) {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _currentStrokePoints.push_back([self uvFromPoint:p]);
    _currentStrokeIntensities.push_back(_activeIntensity);
    _currentStrokeSizes.push_back(_currentBrushSize);

    [[NSCursor disappearingItemCursor] set];
  }
}

- (void)rightMouseUp:(NSEvent *)event {
  if (_state == PAINTING) {
    if (!_currentStrokePoints.empty()) {
      Stroke s;
      s.points = _currentStrokePoints;
      s.intensities = _currentStrokeIntensities;
      s.sizes = _currentStrokeSizes;
      s.isEraser = YES; // Force Eraser
      _strokes.push_back(s);

      _currentStrokePoints.clear();
      _currentStrokeIntensities.clear();
      _currentStrokeSizes.clear();
    }

    // Restore Mode if we toggled it
    if (_tempEraserToggle) {
      _isEraserMode = NO;
      _tempEraserToggle = NO;
      [[NSCursor crosshairCursor] set];
    } else {
      if (_isEraserMode)
        [[NSCursor disappearingItemCursor] set];
      else
        [[NSCursor crosshairCursor] set];
    }
  }
}

- (void)drawInMTKView:(MTKView *)view {
  id<MTLCommandBuffer> cb = [_commandQueue commandBuffer];

  // --- Pass 1: Height Map Generation ---
  if (!_heightMapTexture ||
      _heightMapTexture.width != self.drawableSize.width ||
      _heightMapTexture.height != self.drawableSize.height) {
    if (self.drawableSize.width > 0 && self.drawableSize.height > 0) {
      MTLTextureDescriptor *td = [MTLTextureDescriptor
          texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                       width:self.drawableSize.width
                                      height:self.drawableSize.height
                                   mipmapped:NO];
      td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
      _heightMapTexture = [self.device newTextureWithDescriptor:td];

      _heightMapPassDescriptor = [MTLRenderPassDescriptor renderPassDescriptor];
      _heightMapPassDescriptor.colorAttachments[0].texture = _heightMapTexture;
      _heightMapPassDescriptor.colorAttachments[0].loadAction =
          MTLLoadActionClear;
      _heightMapPassDescriptor.colorAttachments[0].clearColor =
          MTLClearColorMake(0, 0, 0, 0);
      _heightMapPassDescriptor.colorAttachments[0].storeAction =
          MTLStoreActionStore;
    }
  }

  if (_heightMapTexture) {
    id<MTLRenderCommandEncoder> henc =
        [cb renderCommandEncoderWithDescriptor:_heightMapPassDescriptor];

    // Draw completed strokes
    for (size_t i = 0; i < _strokes.size(); ++i) {
      const Stroke &s = _strokes[i];
      if (s.points.empty())
        continue;

      if (s.isEraser) {
        [henc setRenderPipelineState:_eraserPipelineState];
      } else {
        [henc setRenderPipelineState:_strokePipelineState];
      }
      [henc setVertexBytes:s.points.data()
                    length:s.points.size() * sizeof(vector_float2)
                   atIndex:0];
      [henc setVertexBytes:s.intensities.data()
                    length:s.intensities.size() * sizeof(float)
                   atIndex:1];
      [henc setVertexBytes:s.sizes.data()
                    length:s.sizes.size() * sizeof(float)
                   atIndex:2];
      Uniforms u = {};
      u.resolution = vector2((float)self.drawableSize.width,
                             (float)self.drawableSize.height);
      [henc setVertexBytes:&u length:sizeof(u) atIndex:3];

      [henc drawPrimitives:MTLPrimitiveTypePoint
               vertexStart:0
               vertexCount:s.points.size()];
    }
    // Draw current stroke
    if (!_currentStrokePoints.empty()) {
      if (_isEraserMode) {
        [henc setRenderPipelineState:_eraserPipelineState];
      } else {
        [henc setRenderPipelineState:_strokePipelineState];
      }
      [henc setVertexBytes:_currentStrokePoints.data()
                    length:_currentStrokePoints.size() * sizeof(vector_float2)
                   atIndex:0];
      [henc setVertexBytes:_currentStrokeIntensities.data()
                    length:_currentStrokeIntensities.size() * sizeof(float)
                   atIndex:1];
      [henc setVertexBytes:_currentStrokeSizes.data()
                    length:_currentStrokeSizes.size() * sizeof(float)
                   atIndex:2];
      Uniforms u = {};
      u.resolution = vector2((float)self.drawableSize.width,
                             (float)self.drawableSize.height);
      [henc setVertexBytes:&u length:sizeof(u) atIndex:3];

      [henc drawPrimitives:MTLPrimitiveTypePoint
               vertexStart:0
               vertexCount:_currentStrokePoints.size()];
    }
    [henc endEncoding];
  }

  // --- Pass 2: Main Render ---
  MTLRenderPassDescriptor *rpd = view.currentRenderPassDescriptor;
  id<MTLTexture> tex = _streamEngine.currentFrame ? _streamEngine.currentFrame
                                                  : _placeholderTexture;

  if (rpd && tex && _pipelineState) {
    id<MTLRenderCommandEncoder> enc =
        [cb renderCommandEncoderWithDescriptor:rpd];

    // Draw Lenses + Height Map Distortion
    [enc setRenderPipelineState:_pipelineState];
    [enc setFragmentTexture:tex atIndex:0];
    [enc setFragmentTexture:_heightMapTexture ? _heightMapTexture
                                              : _placeholderTexture
                    atIndex:1]; // Bind Height Map

    Uniforms u = {
        {(float)self.drawableSize.width, (float)self.drawableSize.height},
        (int)_lenses.size(),
        (float)CACurrentMediaTime(),
        _globalLensHeight,
        _globalEdgeSoftness,
        _globalLensSlope,
        _globalMinLevel,
        _globalMaxLevel};
    [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
    if (!_lenses.empty())
      [enc setFragmentBytes:_lenses.data()
                     length:_lenses.size() * sizeof(LensData)
                    atIndex:1];
    float v[] = {-1, -1, 0, 1, 1, -1, 1, 1, -1, 1, 0, 0, 1, 1, 1, 0};
    [enc setVertexBytes:v length:sizeof(v) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip
            vertexStart:0
            vertexCount:4];

    [enc endEncoding];
    [cb presentDrawable:view.currentDrawable];
  }
  [cb commit];
}
- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {
}
@end

@interface LensWindow : NSWindow
@end
@implementation LensWindow
- (BOOL)canBecomeKeyWindow {
  return YES;
}
- (BOOL)canBecomeMainWindow {
  return YES;
}
@end

@interface AppDelegate : NSObject <NSApplicationDelegate>
@property(strong) NSWindow *window;
@end
@implementation AppDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)n {
  NSRect r = [[NSScreen mainScreen] frame];
  _window = [[LensWindow alloc]
      initWithContentRect:r
                styleMask:NSWindowStyleMaskBorderless |
                          NSWindowStyleMaskFullSizeContentView
                  backing:NSBackingStoreBuffered
                    defer:NO];
  [_window setLevel:kCGStatusWindowLevel];
  [_window setBackgroundColor:[NSColor clearColor]];
  [_window setOpaque:NO];
  [_window setHasShadow:NO];
  [_window setIgnoresMouseEvents:NO];
  id<MTLDevice> d = MTLCreateSystemDefaultDevice();

  // Pass the specific Window ID (windowNumber) to the view
  [_window setContentView:[[LensView alloc]
                              initWithFrame:r
                                     device:d
                                   windowID:(CGWindowID)_window.windowNumber]];

  [_window makeKeyAndOrderFront:nil];
}
@end
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:
             NSApplicationActivationPolicyRegular]; // Ensure we can capture
                                                    // keys
    [app activateIgnoringOtherApps:YES];
    AppDelegate *delegate = [[AppDelegate alloc] init];
    [app setDelegate:delegate];
    [app run];
  }
  return 0;
}
// brew install sdl2
// clang++ -o Lens Lens.mm -framework Cocoa -framework Metal -framework
// MetalKit -framework QuartzCore -framework ScreenCaptureKit -framework
// CoreVideo -framework CoreMedia -fobjc-arc -std=c++17
// ./Lens
