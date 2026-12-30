// SPDX-License-Identifier: BSD-2-Clause-Patent
// Unit tests for ErhaiMenuBarRenderer width stability and offscreen rendering.
#import "MenuBarRenderer.h"
#import "StatusFormat.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static ErhaiPrefs barPrefs(BOOL cpu, BOOL mem, BOOL net, BOOL power, BOOL dual) {
    ErhaiPrefs p;
    memset(&p, 0, sizeof(p));
    p.flags[ErhaiFlagBarCpu] = cpu;
    p.flags[ErhaiFlagBarMemory] = mem;
    p.flags[ErhaiFlagBarNetwork] = net;
    p.flags[ErhaiFlagBarPower] = power;
    p.flags[ErhaiFlagBarPowerOnBattery] = power;
    p.flags[ErhaiFlagBarNetDualStacked] = dual;
    p.refreshSec = 2.0;
    return p;
}

static uint8_t *copyPixelsAndCheckMargins(CGImageRef img, CGFloat width, CGFloat scale, size_t *outLen) {
    assert(img != NULL);
    assert(isfinite(width) && width > 0.0);
    size_t pxW = CGImageGetWidth(img);
    size_t pxH = CGImageGetHeight(img);
    assert(pxW > 0 && pxH > 0);
    assert(pxW == (size_t)llround(width * scale));
    assert(pxH == (size_t)llround(22.0 * scale));

    size_t rowBytes = pxW * 4u;
    size_t totalBytes = pxH * rowBytes;
    uint8_t *pixels = (uint8_t *)calloc(1u, totalBytes);
    assert(pixels != NULL);

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    assert(cs != NULL);
    CGContextRef ctx = CGBitmapContextCreate(
        pixels, pxW, pxH, 8, rowBytes, cs,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    assert(ctx != NULL);
    CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, (CGFloat)pxW, (CGFloat)pxH), img);
    CGContextRelease(ctx);

    BOOL anyInk = NO;
    BOOL leftEdgeClipped = NO;
    BOOL rightEdgeClipped = NO;
    for (size_t y = 0; y < pxH; ++y) {
        const uint8_t *row = pixels + y * rowBytes;
        if (row[3] != 0) leftEdgeClipped = YES;
        if (row[(pxW - 1u) * 4u + 3u] != 0) rightEdgeClipped = YES;
        for (size_t x = 0; x < pxW; ++x) {
            if (row[x * 4u + 3u] != 0) {
                anyInk = YES;
                break;
            }
        }
    }

    assert(anyInk);
    assert(!leftEdgeClipped);
    assert(!rightEdgeClipped);
    if (outLen) *outLen = totalBytes;
    return pixels;
}

static CGFloat renderWidth(ErhaiMenuBarRenderer *renderer, ErhaiPrefs prefs,
                           ErhaiCpuSample cpu, ErhaiMemSample mem,
                           ErhaiNetSample net, ErhaiPowerSample pwr,
                           NSAppearance *appearance, CGFloat scale, BOOL checkPixels) {
    CGFloat w = 0.0;
    CGImageRef img = [renderer createBarCGImageForPrefs:prefs
                                                    cpu:cpu
                                                 memory:mem
                                                network:net
                                                  power:pwr
                                             appearance:appearance
                                                  scale:scale
                                               outWidth:&w];
    assert(img != NULL);
    assert(isfinite(w) && w > 0.0);
    assert(CGImageGetWidth(img) == (size_t)llround(w * scale));
    assert(CGImageGetHeight(img) == (size_t)llround(22.0 * scale));
    if (checkPixels) {
        free(copyPixelsAndCheckMargins(img, w, scale, NULL));
    }
    CGImageRelease(img);
    return w;
}

static CGFloat testSingleLineNetworkWidthInvariance(ErhaiMenuBarRenderer *renderer, NSAppearance *aqua) {
    const uint64_t kib = 1024ULL;
    const uint64_t mib = 1024ULL * kib;
    const uint64_t gib = 1024ULL * mib;
    const uint64_t rates[] = {
        0ULL,
        512ULL,
        99ULL * kib,
        100ULL * kib,
        999ULL * kib,
        mib,
        (uint64_t)(9.9 * (double)mib + 0.5),
        10ULL * mib,
        (uint64_t)(99.9 * (double)mib + 0.5),
        100ULL * mib,
        999ULL * mib,
        1023ULL * mib,
        gib,
        (uint64_t)(9.99 * (double)gib + 0.5),
    };

    ErhaiPrefs prefs = barPrefs(YES, YES, YES, YES, NO);
    ErhaiCpuSample cpu = { .valid = YES, .totalPercent = 26.0 };
    ErhaiMemSample mem = { .valid = YES, .usedPercent = 61.0 };
    ErhaiPowerSample pwr = { .valid = YES, .online = YES, .inputW = 67.0, .fastCharging = YES };

    ErhaiBarLayerState state;
    memset(&state, 0, sizeof(state));

    // Invalid network sample starts at the exact same reserved width as live rates.
    ErhaiNetSample invalidNet = {0};
    CGFloat baselineW = renderWidth(renderer, prefs, cpu, mem, invalidNet, pwr, aqua, 2.0, YES);
    bool initialResize = erhai_bar_commit_needs_resize(&state, baselineW, 2.0);
    assert(initialResize);

    for (size_t i = 0; i < sizeof(rates) / sizeof(rates[0]); ++i) {
        // Download-dominant (arrow.down)
        ErhaiNetSample rxDom = { .valid = YES, .rxBytesPerSec = rates[i], .txBytesPerSec = 0ULL };
        CGFloat wRx = renderWidth(renderer, prefs, cpu, mem, rxDom, pwr, aqua, 2.0, NO);
        bool resizeRx = erhai_bar_commit_needs_resize(&state, wRx, 2.0);
        assert(wRx == baselineW);
        assert(!resizeRx);

        // Upload-dominant (arrow.up when >= 1024 B/s)
        ErhaiNetSample txDom = { .valid = YES, .rxBytesPerSec = 0ULL, .txBytesPerSec = rates[i] };
        CGFloat wTx = renderWidth(renderer, prefs, cpu, mem, txDom, pwr, aqua, 2.0, NO);
        bool resizeTx = erhai_bar_commit_needs_resize(&state, wTx, 2.0);
        assert(wTx == baselineW);
        assert(!resizeTx);
    }

    return baselineW;
}

static void testPercentAndPowerWidthInvariance(ErhaiMenuBarRenderer *renderer, NSAppearance *aqua, CGFloat baselineW) {
    ErhaiPrefs prefs = barPrefs(YES, YES, YES, YES, NO);
    ErhaiNetSample net = { .valid = YES, .rxBytesPerSec = 24ULL * 1024ULL * 1024ULL };

    const double pcts[] = { 0.0, 5.0, 26.0, 99.0, 99.6, 100.0 };
    const double watts[] = { 0.0, 5.2, 9.9, 10.0, 67.0, 100.0, 140.0, 999.0 };

    // Invalid CPU, memory, and power placeholders ("--") match the reserved width.
    ErhaiCpuSample invalidCpu = {0};
    ErhaiMemSample invalidMem = {0};
    ErhaiPowerSample invalidPwr = {0};
    CGFloat wInvalid = renderWidth(renderer, prefs, invalidCpu, invalidMem, net, invalidPwr, aqua, 2.0, YES);
    assert(wInvalid == baselineW);

    for (size_t i = 0; i < sizeof(pcts) / sizeof(pcts[0]); ++i) {
        ErhaiCpuSample cpu = { .valid = YES, .totalPercent = pcts[i] };
        ErhaiMemSample mem = { .valid = YES, .usedPercent = pcts[i] };
        ErhaiPowerSample pwr = { .valid = YES, .online = YES, .inputW = 67.0, .fastCharging = NO };
        CGFloat w = renderWidth(renderer, prefs, cpu, mem, net, pwr, aqua, 2.0, NO);
        assert(w == baselineW);
    }

    for (size_t i = 0; i < sizeof(watts) / sizeof(watts[0]); ++i) {
        ErhaiCpuSample cpu = { .valid = YES, .totalPercent = 100.0 };
        ErhaiMemSample mem = { .valid = YES, .usedPercent = 100.0 };
        for (int fast = 0; fast < 2; ++fast) {
            ErhaiPowerSample onlinePwr = { .valid = YES, .online = YES, .inputW = watts[i], .fastCharging = fast != 0 };
            CGFloat wOn = renderWidth(renderer, prefs, cpu, mem, net, onlinePwr, aqua, 2.0, NO);
            assert(wOn == baselineW);

            ErhaiPowerSample battPwr = { .valid = YES, .online = NO, .loadW = watts[i], .fastCharging = fast != 0 };
            CGFloat wBat = renderWidth(renderer, prefs, cpu, mem, net, battPwr, aqua, 2.0, NO);
            assert(wBat == baselineW);
        }
    }
}

static CGFloat testDualRowNetworkWidthAndBounds(ErhaiMenuBarRenderer *renderer, NSAppearance *aqua) {
    const uint64_t kib = 1024ULL;
    const uint64_t mib = 1024ULL * kib;
    const uint64_t gib = 1024ULL * mib;
    const uint64_t pairs[][2] = {
        { 0ULL, 0ULL },
        { 999ULL * kib, 512ULL },
        { 12ULL * mib, (uint64_t)(99.9 * (double)mib + 0.5) },
        { 1023ULL * mib, 1023ULL * mib },
        { (uint64_t)(9.99 * (double)gib + 0.5), gib },
    };

    ErhaiPrefs allDual = barPrefs(YES, YES, YES, YES, YES);
    ErhaiCpuSample cpu = { .valid = YES, .totalPercent = 100.0 };
    ErhaiMemSample mem = { .valid = YES, .usedPercent = 100.0 };
    ErhaiPowerSample pwr = { .valid = YES, .online = YES, .inputW = 140.0, .fastCharging = YES };
    ErhaiNetSample first = { .valid = YES, .rxBytesPerSec = pairs[0][0], .txBytesPerSec = pairs[0][1] };
    CGFloat dualW = renderWidth(renderer, allDual, cpu, mem, first, pwr, aqua, 2.0, YES);

    for (size_t i = 0; i < sizeof(pairs) / sizeof(pairs[0]); ++i) {
        ErhaiNetSample net = { .valid = YES, .rxBytesPerSec = pairs[i][0], .txBytesPerSec = pairs[i][1] };
        CGFloat w = renderWidth(renderer, allDual, cpu, mem, net, pwr, aqua, 2.0, NO);
        assert(w == dualW);
    }

    // Dual-row column alone with widest 1023 MB/s on both rows must stay inside its margins.
    ErhaiPrefs netOnlyDual = barPrefs(NO, NO, YES, NO, YES);
    ErhaiNetSample peakNet = { .valid = YES, .rxBytesPerSec = 1023ULL * mib, .txBytesPerSec = 1023ULL * mib };
    CGFloat netOnlyW = renderWidth(renderer, netOnlyDual, cpu, mem, peakNet, pwr, aqua, 2.0, YES);

    // Extreme dual-row overflow expands cleanly instead of drawing leftward across margins.
    ErhaiNetSample hugeNet = { .valid = YES, .rxBytesPerSec = 100000ULL * gib, .txBytesPerSec = 100000ULL * gib };
    CGFloat hugeNetOnlyW = renderWidth(renderer, netOnlyDual, cpu, mem, hugeNet, pwr, aqua, 2.0, YES);
    assert(hugeNetOnlyW > netOnlyW);
    return dualW;
}

static void testPeakAppearanceScaleAndFallback(ErhaiMenuBarRenderer *renderer,
                                               NSAppearance *aqua,
                                               NSAppearance *dark,
                                               CGFloat baselineW) {
    const uint64_t mib = 1024ULL * 1024ULL;
    const uint64_t gib = 1024ULL * mib;
    ErhaiPrefs prefs = barPrefs(YES, YES, YES, YES, NO);

    // Peak normal values across Light/Dark and 1x/2x: identical width, distinct Light/Dark pixels, zero edge clipping.
    ErhaiCpuSample peakCpu = { .valid = YES, .totalPercent = 100.0 };
    ErhaiMemSample peakMem = { .valid = YES, .usedPercent = 100.0 };
    ErhaiNetSample peakNet = { .valid = YES, .rxBytesPerSec = 1023ULL * mib };
    ErhaiPowerSample peakPwr = { .valid = YES, .online = YES, .inputW = 140.0, .fastCharging = YES };

    CGFloat wAqua2x = 0.0, wDark2x = 0.0;
    CGImageRef aquaImg = [renderer createBarCGImageForPrefs:prefs cpu:peakCpu memory:peakMem network:peakNet power:peakPwr
                                                 appearance:aqua scale:2.0 outWidth:&wAqua2x];
    CGImageRef darkImg = [renderer createBarCGImageForPrefs:prefs cpu:peakCpu memory:peakMem network:peakNet power:peakPwr
                                                 appearance:dark scale:2.0 outWidth:&wDark2x];
    assert(wAqua2x == baselineW && wDark2x == baselineW);
    size_t aquaLen = 0, darkLen = 0;
    uint8_t *aquaPx = copyPixelsAndCheckMargins(aquaImg, wAqua2x, 2.0, &aquaLen);
    uint8_t *darkPx = copyPixelsAndCheckMargins(darkImg, wDark2x, 2.0, &darkLen);
    assert(aquaLen == darkLen && memcmp(aquaPx, darkPx, aquaLen) != 0);
    free(aquaPx);
    free(darkPx);
    CGImageRelease(aquaImg);
    CGImageRelease(darkImg);

    CGFloat wAqua1x = renderWidth(renderer, prefs, peakCpu, peakMem, peakNet, peakPwr, aqua, 1.0, YES);
    assert(wAqua1x == baselineW);
    CGFloat wNilApp = renderWidth(renderer, prefs, peakCpu, peakMem, peakNet, peakPwr, nil, 2.0, YES);
    assert(wNilApp == baselineW);

    // Invalid scale values fail safely with NULL.
    CGFloat ignoredW = 0.0;
    CGImageRef badZero = [renderer createBarCGImageForPrefs:prefs cpu:peakCpu memory:peakMem network:peakNet power:peakPwr
                                                 appearance:aqua scale:0.0 outWidth:&ignoredW];
    CGImageRef badNan = [renderer createBarCGImageForPrefs:prefs cpu:peakCpu memory:peakMem network:peakNet power:peakPwr
                                                appearance:aqua scale:NAN outWidth:&ignoredW];
    assert(badZero == NULL);
    assert(badNan == NULL);

    // Extreme values above normal bounds still expand cleanly without clipping.
    ErhaiNetSample hugeNet = { .valid = YES, .rxBytesPerSec = 100ULL * gib };
    ErhaiPowerSample hugePwr = { .valid = YES, .online = YES, .inputW = 1234.0 };
    CGFloat expandedW = renderWidth(renderer, prefs, peakCpu, peakMem, hugeNet, hugePwr, aqua, 2.0, YES);
    assert(expandedW > baselineW);

    // All metrics hidden: renders the fallback gauge icon cleanly.
    ErhaiPrefs nonePrefs = barPrefs(NO, NO, NO, NO, NO);
    CGFloat gaugeW = renderWidth(renderer, nonePrefs, peakCpu, peakMem, peakNet, peakPwr, aqua, 2.0, YES);
    assert(gaugeW > 0.0 && gaugeW < baselineW);
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSAppearance *aqua = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        NSAppearance *dark = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        assert(aqua != nil && dark != nil);
        ErhaiMenuBarRenderer *renderer = [[ErhaiMenuBarRenderer alloc] init];
        assert(renderer != nil);

        CGFloat singleW = testSingleLineNetworkWidthInvariance(renderer, aqua);
        testPercentAndPowerWidthInvariance(renderer, aqua, singleW);
        CGFloat dualW = testDualRowNetworkWidthAndBounds(renderer, aqua);
        testPeakAppearanceScaleAndFallback(renderer, aqua, dark, singleW);

        printf("menubar_test: passed (single=%.0fpt, dual=%.0fpt)\n", singleW, dualW);
    }
    return 0;
}
