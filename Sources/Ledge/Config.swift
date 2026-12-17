import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

/// If the bar looks a hair too tall or too short on your display, nudge it here (in points).
let notchHeightAdjustment: CGFloat = 0

/// Ambient colour wash behind the big dock, and the cover's glow colour. Both are built from the
/// album's hue at a fixed perceived lightness (0 = black, 1 = white), so every cover ends up about
/// equally bright. Colourful covers and grey ones (white, black, grey) are tuned separately so they
/// feel equal to each other:
///   `ambientLightness` / `glowLightness`: how light the wash / glow is.
///   `ambientGreyLift` / `glowGreyLift`: extra lightness for grey covers, which have no colour to help them show.
///   `ambientColourGain` / `ambientGreyGain`: wash strength for colourful / grey covers (times `ambientStrength`).
///   `glowColourGain` / `glowGreyGain`: glow strength for colourful / grey covers (times `hoverHalo`).
///   `greyDarkDamp`: how much weaker the wash and glow are for black / very dark grey covers (0 = no change).
let ambientLightness: Double = 0.28
let ambientStrength: Double = 0.9
let ambientGreyLift: Double = 0.05
let ambientColourGain: Double = 0.88
let ambientGreyGain: Double = 0.68
let glowLightness: Double = 0.72
let glowGreyLift: Double = 0.06
let glowColourGain: Double = 0.72
let glowGreyGain: Double = 0.66
let greyDarkDamp: Double = 0.25

/// Cover hover: the cover lifts a little on a soft spring, brightens a touch and gets a faint, steady
/// halo in the album's glow colour. While paused it only lifts.
/// `hoverLift`: how much bigger the cover gets (1.03 = 3%).
/// `hoverBrighten`: how much brighter the artwork gets (0 = off).
/// `hoverHalo`: strength of the halo (times the album's `glowGain`; 0 = off).
let hoverLift: CGFloat = 1.025
let hoverBrighten: Double = 0.015
/// How long (in milliseconds) the pointer has to rest on the notch before the dock opens, so passing
/// over it on the way to a menu bar item doesn't open it.
let openDelay = 100
/// Click-to-open mode: how much the closed notch grows while the pointer is on it (1.04 = 4%).
let notchHoverZoom: CGFloat = 1.04
/// How much the notch grows for a moment when a trackpad gesture lands.
let notchPopZoom: CGFloat = 1.04
let hoverHalo: Double = 0.16
/// Strength of the hairline edges. The cover's is flat at this value; the dock's fades in from the top
/// and reaches it at the bottom, so the two match where the dock's edge is strongest.
let hairlineStrength: Double = 0.2
/// Colours follow Spotify's own lyrics screen, fitted to it on 126 real covers (see `analyzeAlbum`).
/// The wash is the Spotify colour the cover matches. The bars are centred on the cover's own colour
/// (kept visible on black, see `barLightnessRange`): a little lighter at the top in Spotify's lyric hue,
/// a little darker at the bottom.
/// `barGradientStep`: how much lighter the top / darker the bottom is than the middle.
/// `barBottomFloor`: the bottom never gets darker than this, so it still shows on black.
/// `barGreyMiddle`: lightness of the middle of the bars on grey covers.
let barGradientStep: Double = 0.10
let barBottomFloor: Double = 0.50
let barGreyMiddle: Double = 0.72

/// Live equalizer: each bar follows one frequency band of what Spotify is playing (needs macOS 14.2+
/// and permission to record app audio; otherwise the bars fall back to a simulated dance).
/// `audioBands`: the band for each bar, low to high, in Hz. Six bands, evenly spaced on a log scale
/// (each about 2.5 times the last), as the ear hears pitch: bass, low mids, mids, upper mids, presence,
/// treble.
/// `audioRangeDb`: how many dB below a band's recent peak counts as an empty bar (smaller = jumpier).
/// `audioContrast`: above 1 makes the bars snap more between low and high.
/// `audioPeakFall`: how fast (dB per second) the auto gain adapts after a loud part ends.
/// `audioRelease`: how fast (bar heights per second) a bar may fall; it always rises instantly.
let audioBands: [(low: Double, high: Double)] = [(40, 100), (100, 250), (250, 630), (630, 1600),
                                                 (1600, 4000), (4000, 10000)]
let audioRangeDb: Float = 18
let audioContrast: Float = 1.8
let audioPeakFall: Float = 4
let audioRelease: Float = 4
