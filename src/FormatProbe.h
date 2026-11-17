#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// First-run format capability detection. The probe asks AVFoundation and the bundled FFmpeg which of a curated
// candidate list of audio extensions they can play; the result is saved in the user defaults as FormatCapabilities =
// {ProbeVersion, AppVersion, AudioExtensions, FfmpegExtensions} and gates adding files on later launches.
// Extensions are lowercase with a leading dot (".mp3").
extern NSString* const kFormatCapabilitiesKey;
extern const NSInteger kFormatProbeVersion;

// The fixed list the app accepted before detection: the fallback when probing fails.
NSArray<NSString*>* formatProbeStaticExtensions(void);
// Every extension the probe may return. Saved playlists accept all of them, detected or not.
NSArray<NSString*>* formatProbeCandidateExtensions(void);
// Lowercase, leading dot, deduplicated and sorted; non-strings and empty entries are dropped.
NSArray<NSString*>* formatProbeNormalize(NSArray* extensions);
// The normalised union of the lists.
NSArray<NSString*>* formatProbeMerge(NSArray<NSArray*>* lists);
// .raw/.pcm/.wav plus what FFmpeg and AVFoundation report; the static list if probing fails. Never empty.
// ffmpegRouted receives the detected extensions that only FFmpeg plays (see formatProbeFFmpegFallbackExtensions).
NSArray<NSString*>* formatProbeDetect(NSArray<NSString*>* _Nullable* _Nullable ffmpegRouted);
// The FFmpeg-routed candidates whose demuxer and decoder are in the bundled FFmpeg.
NSArray<NSString*>* formatProbeFFmpegExtensions(void);
// The AVFoundation-routed candidates among the extensions of AVURLAsset's audio types.
NSArray<NSString*>* formatProbeAVFoundationExtensions(void);
// The AVFoundation-routed entries of the static list missing from avfoundation that the bundled FFmpeg can play,
// so no format accepted before detection is lost. Playback sends them straight to FFmpeg.
NSArray<NSString*>* formatProbeFFmpegFallbackExtensions(NSArray<NSString*>* avfoundation);
// The saved list when capabilities is a well-formed object from this probe version and app version; nil means
// a re-probe is needed. Saved entries outside the candidate list are ignored. ffmpegRouted receives the saved
// FFmpeg-only extensions.
NSArray<NSString*>* _Nullable formatProbeSavedExtensions(id _Nullable capabilities, NSString* appVersion,
                                                         NSArray<NSString*>* _Nullable* _Nullable ffmpegRouted);
// The object saved under kFormatCapabilitiesKey.
NSDictionary<NSString*, id>* formatProbeCapabilities(NSArray<NSString*>* extensions, NSArray<NSString*>* ffmpegRouted,
                                                     NSString* appVersion);
// Returns the saved list, or (when it is missing, stale or force is YES) probes and saves the result. Extra keys
// in a saved object are kept. ffmpegRouted receives the FFmpeg-only extensions.
NSArray<NSString*>* formatProbeLoad(NSUserDefaults* defaults, NSString* appVersion, BOOL force,
                                    NSArray<NSString*>* _Nullable* _Nullable ffmpegRouted);

NS_ASSUME_NONNULL_END
