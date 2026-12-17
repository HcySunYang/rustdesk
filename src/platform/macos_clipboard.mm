// Native macOS AppKit NSPasteboard bridge for VibeRemote clipboard sync.
// Uses NSPasteboardContentsCurrentHostOnly (macOS 10.12+) so clipboard contents
// written by VibeRemote are not re-broadcast via macOS Universal Clipboard, and
// inspects pasteboard type metadata for com.apple.is-remote-clipboard without
// resolving lazy remote data providers.
// Privacy redline: NEVER log clipboard text, filenames, or binary payloads.

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#include <cstddef>
#include <cstdint>
#include <limits>

namespace {

NSString *const kRemoteUniversalClipboardType = @"com.apple.is-remote-clipboard";
NSString *const kSvgPasteboardType = @"public.svg-image";

enum MacClipboardKind : uint32_t {
    kMacClipText = 1,
    kMacClipRtf = 2,
    kMacClipHtml = 3,
    kMacClipImagePng = 4,
    kMacClipImageRgba = 5,
    kMacClipImageSvg = 6,
    kMacClipFileUrl = 7,
    kMacClipSpecial = 8,
};

struct MacClipboardEntry {
    uint32_t kind;
    const uint8_t *data_ptr;
    size_t data_len;
    const uint8_t *name_ptr;
    size_t name_len;
    size_t width;
    size_t height;
};

NSString *_Nullable MakeUtf8String(const uint8_t *ptr, size_t len) {
    if (len == 0) {
        return @"";
    }
    if (ptr == nullptr) {
        return nil;
    }
    return [[NSString alloc] initWithBytes:ptr length:len encoding:NSUTF8StringEncoding];
}

NSImage *_Nullable MakeImageFromRgba(
    const uint8_t *ptr,
    size_t len,
    size_t width,
    size_t height) {
    if (ptr == nullptr || width == 0 || height == 0) {
        return nil;
    }
    if (width > std::numeric_limits<size_t>::max() / 4) {
        return nil;
    }
    const size_t bytesPerRow = width * 4;
    if (height > std::numeric_limits<size_t>::max() / bytesPerRow) {
        return nil;
    }
    const size_t expectedLen = bytesPerRow * height;
    if (len != expectedLen) {
        return nil;
    }

    CFDataRef cfData = CFDataCreate(kCFAllocatorDefault, ptr, static_cast<CFIndex>(len));
    if (cfData == nullptr) {
        return nil;
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(cfData);
    CFRelease(cfData);
    if (provider == nullptr) {
        return nil;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    if (colorSpace == nullptr) {
        CGDataProviderRelease(provider);
        return nil;
    }
    CGImageRef cgImage = CGImageCreate(
        width,
        height,
        8,
        32,
        bytesPerRow,
        colorSpace,
        static_cast<CGBitmapInfo>(kCGBitmapByteOrderDefault) |
            static_cast<CGBitmapInfo>(kCGImageAlphaLast),
        provider,
        nullptr,
        false,
        kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    if (cgImage == nullptr) {
        return nil;
    }

    NSImage *image = [[NSImage alloc]
        initWithCGImage:cgImage
                   size:NSMakeSize(static_cast<CGFloat>(width), static_cast<CGFloat>(height))];
    CGImageRelease(cgImage);
    return image;
}

bool IsRemoteUniversalClipboardOnPasteboard(NSPasteboard *pb) {
    if (pb == nil) {
        return false;
    }
    NSArray<NSPasteboardType> *types = [pb types];
    if (types != nil && [types containsObject:kRemoteUniversalClipboardType]) {
        return true;
    }
    NSArray<NSPasteboardItem *> *items = [pb pasteboardItems];
    if (items != nil) {
        for (NSPasteboardItem *item in items) {
            NSArray<NSPasteboardType> *itemTypes = [item types];
            if (itemTypes != nil && [itemTypes containsObject:kRemoteUniversalClipboardType]) {
                return true;
            }
        }
    }
    return false;
}

bool SetFormatsLocalOnlyOnPasteboard(
    NSPasteboard *pb,
    const MacClipboardEntry *entries,
    size_t count,
    int64_t *out_change_count) {
    if (pb == nil) {
        return false;
    }

    NSInteger changeCount =
        [pb prepareForNewContentsWithOptions:NSPasteboardContentsCurrentHostOnly];

    NSPasteboardItem *mainItem = [[NSPasteboardItem alloc] init];
    BOOL hasMainItemData = NO;
    NSMutableArray<id<NSPasteboardWriting>> *writeObjects = [NSMutableArray array];

    for (size_t i = 0; i < count; ++i) {
        const MacClipboardEntry &e = entries[i];
        switch (e.kind) {
            case kMacClipText: {
                NSString *str = MakeUtf8String(e.data_ptr, e.data_len);
                if (str != nil) {
                    [mainItem setString:str forType:NSPasteboardTypeString];
                    hasMainItemData = YES;
                }
                break;
            }
            case kMacClipRtf: {
                NSString *str = MakeUtf8String(e.data_ptr, e.data_len);
                if (str != nil) {
                    [mainItem setString:str forType:NSPasteboardTypeRTF];
                    hasMainItemData = YES;
                }
                break;
            }
            case kMacClipHtml: {
                NSString *str = MakeUtf8String(e.data_ptr, e.data_len);
                if (str != nil) {
                    [mainItem setString:str forType:NSPasteboardTypeHTML];
                    hasMainItemData = YES;
                }
                break;
            }
            case kMacClipImagePng: {
                if (e.data_ptr != nullptr && e.data_len > 0) {
                    NSData *nsData = [NSData dataWithBytes:e.data_ptr length:e.data_len];
                    if (nsData != nil) {
                        NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
                        [item setData:nsData forType:NSPasteboardTypePNG];
                        [writeObjects addObject:item];
                    }
                }
                break;
            }
            case kMacClipImageRgba: {
                NSImage *img = MakeImageFromRgba(e.data_ptr, e.data_len, e.width, e.height);
                if (img != nil) {
                    [writeObjects addObject:img];
                }
                break;
            }
            case kMacClipImageSvg: {
                NSString *str = MakeUtf8String(e.data_ptr, e.data_len);
                if (str != nil) {
                    NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
                    [item setString:str forType:kSvgPasteboardType];
                    [writeObjects addObject:item];
                }
                break;
            }
            case kMacClipFileUrl: {
                NSString *pathStr = MakeUtf8String(e.data_ptr, e.data_len);
                if (pathStr != nil && pathStr.length > 0) {
                    NSURL *fileUrl = [NSURL fileURLWithPath:pathStr];
                    NSString *abs = fileUrl.absoluteString;
                    if (abs != nil) {
                        NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
                        [item setString:abs forType:NSPasteboardTypeFileURL];
                        [writeObjects addObject:item];
                    }
                }
                break;
            }
            case kMacClipSpecial: {
                NSString *typeName = MakeUtf8String(e.name_ptr, e.name_len);
                if (typeName != nil && typeName.length > 0) {
                    NSData *nsData =
                        (e.data_ptr != nullptr && e.data_len > 0)
                            ? [NSData dataWithBytes:e.data_ptr length:e.data_len]
                            : [NSData data];
                    [mainItem setData:nsData forType:typeName];
                    hasMainItemData = YES;
                }
                break;
            }
            default:
                break;
        }
    }

    if (hasMainItemData) {
        [writeObjects insertObject:mainItem atIndex:0];
    }

    BOOL ok = YES;
    if (writeObjects.count > 0) {
        ok = [pb writeObjects:writeObjects];
        changeCount = [pb changeCount];
    }
    if (out_change_count != nullptr) {
        *out_change_count = static_cast<int64_t>(changeCount);
    }
    return ok == YES;
}

} // namespace

extern "C" int64_t MacClipboardChangeCount() {
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        if (pb == nil) {
            return 0;
        }
        return static_cast<int64_t>([pb changeCount]);
    }
}

extern "C" bool MacClipboardIsRemoteUniversal() {
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        return IsRemoteUniversalClipboardOnPasteboard(pb);
    }
}

extern "C" bool MacClipboardSetFormatsLocalOnly(
    const MacClipboardEntry *entries,
    size_t count,
    int64_t *out_change_count) {
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        return SetFormatsLocalOnlyOnPasteboard(pb, entries, count, out_change_count);
    }
}

extern "C" bool MacClipboardTestUniquePasteboardRoundTrip() {
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
        if (pb == nil) {
            return false;
        }

        const char text[] = "vibe-local-only";
        const char ownerName[] = "dyn.com.rustdesk.owner";
        const uint8_t ownerVal[] = {0x01};
        const MacClipboardEntry entries[2] = {
            {kMacClipText, reinterpret_cast<const uint8_t *>(text), sizeof(text) - 1, nullptr, 0,
             0, 0},
            {kMacClipSpecial, ownerVal, sizeof(ownerVal),
             reinterpret_cast<const uint8_t *>(ownerName), sizeof(ownerName) - 1, 0, 0},
        };

        int64_t ccAfterLocal = 0;
        const bool wroteLocal =
            SetFormatsLocalOnlyOnPasteboard(pb, entries, 2, &ccAfterLocal);
        NSString *readText = [pb stringForType:NSPasteboardTypeString];
        NSData *readOwner = [pb dataForType:@"dyn.com.rustdesk.owner"];
        const bool localIsNotRemote = !IsRemoteUniversalClipboardOnPasteboard(pb);

        // Simulate a Universal Clipboard remote marker without touching generalPasteboard.
        [pb clearContents];
        NSPasteboardItem *remoteItem = [[NSPasteboardItem alloc] init];
        [remoteItem setData:[NSData data] forType:kRemoteUniversalClipboardType];
        [remoteItem setString:@"remote" forType:NSPasteboardTypeString];
        const BOOL wroteRemote = [pb writeObjects:@[remoteItem]];
        const bool detectedRemote = IsRemoteUniversalClipboardOnPasteboard(pb);

        [pb releaseGlobally];

        return wroteLocal && ccAfterLocal > 0 && [readText isEqualToString:@"vibe-local-only"] &&
               readOwner.length == 1 &&
               static_cast<const uint8_t *>(readOwner.bytes)[0] == 0x01 && localIsNotRemote &&
               wroteRemote == YES && detectedRemote;
    }
}
