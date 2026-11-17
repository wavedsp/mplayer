#import "../src/MPlayerApp.mm"

static void check(BOOL condition, NSString* message)
{
    if (!condition) {
        NSLog(@"FAIL: %@", message);
        std::exit(1);
    }
}

static NSGridView* settingsGrid(NSView* view)
{
    if ([view isKindOfClass:NSGridView.class]) return (NSGridView*)view;
    for (NSView* child in view.subviews) {
        NSGridView* grid = settingsGrid(child);
        if (grid != nil) return grid;
    }
    return nil;
}

static NSButton* buttonWithTitle(NSView* view, NSString* title)
{
    if ([view isKindOfClass:NSButton.class] && [((NSButton*)view).title isEqualToString:title]) {
        return (NSButton*)view;
    }
    for (NSView* child in view.subviews) {
        NSButton* button = buttonWithTitle(child, title);
        if (button != nil) return button;
    }
    return nil;
}

static void editSettings(MPlayerAppDelegate* delegate, NSInteger theme, NSInteger accent, BOOL save,
                         BOOL changeRaw = YES)
{
    NSLog(@"Checking theme %ld, scheme %ld, %@", theme, accent, save ? @"Save" : @"Cancel");
    const BOOL previousNetEase = [NSUserDefaults.standardUserDefaults boolForKey:kDefaultsNetEaseLyrics];
    NSTimer* driver = [NSTimer timerWithTimeInterval:0.05 repeats:NO block:^(NSTimer* timer) {
        (void)timer;
        NSGridView* grid = settingsGrid(NSApp.modalWindow.contentView);
        check(grid.numberOfRows == 7, @"Settings exposes appearance and online lookup");
        [NSApp.modalWindow makeFirstResponder:nil];
        NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
        NSPopUpButton* themePopup = (NSPopUpButton*)[grid cellAtColumnIndex:1 rowIndex:4].contentView;
        NSPopUpButton* accentPopup = (NSPopUpButton*)[grid cellAtColumnIndex:1 rowIndex:5].contentView;
        NSButton* netEase = (NSButton*)[grid cellAtColumnIndex:1 rowIndex:6].contentView;
        check([netEase isKindOfClass:NSButton.class] &&
              (netEase.state == NSControlStateValueOn) == previousNetEase,
              @"Settings restores the NetEase lyrics preference");
        netEase.state = previousNetEase ? NSControlStateValueOff : NSControlStateValueOn;
        check([accentPopup.itemTitles isEqualToArray:@[@"Blue", @"Green", @"Red", @"Purple", @"Grey"]],
              @"Settings offers all five WPlayer color schemes");
        NSUInteger oldTheme = [themeNames() indexOfObject:[defaults stringForKey:kDefaultsTheme]];
        NSUInteger oldAccent = [accentNames() indexOfObject:[defaults stringForKey:kDefaultsAccent]];
        NSTextField* rate = (NSTextField*)[grid cellAtColumnIndex:1 rowIndex:0].contentView;
        check(rate.integerValue == [defaults integerForKey:kDefaultsRawRate],
              @"Displayed sample rate round-trips without localized grouping separators");
        check(themePopup.indexOfSelectedItem == static_cast<NSInteger>(oldTheme == NSNotFound ? 0 : oldTheme),
              @"Settings restores theme");
        check(accentPopup.indexOfSelectedItem == static_cast<NSInteger>(oldAccent == NSNotFound ? 0 : oldAccent),
              @"Settings restores color scheme");
        [themePopup selectItemAtIndex:theme];
        [accentPopup selectItemAtIndex:accent];
        if (changeRaw) {
            rate.stringValue = @"48000";
            [(NSPopUpButton*)[grid cellAtColumnIndex:1 rowIndex:1].contentView selectItemAtIndex:1];
            [(NSPopUpButton*)[grid cellAtColumnIndex:1 rowIndex:2].contentView selectItemAtIndex:2];
        }
        NSButton* button = buttonWithTitle(NSApp.modalWindow.contentView, save ? @"Save" : @"Cancel");
        check(button != nil, @"Settings has Save/Cancel buttons");
        [button performClick:nil];
    }];
    [NSRunLoop.currentRunLoop addTimer:driver forMode:NSModalPanelRunLoopMode];
    [delegate showSettings:nil];
    check([NSUserDefaults.standardUserDefaults boolForKey:kDefaultsNetEaseLyrics] ==
              (save ? !previousNetEase : previousNetEase),
          @"NetEase lyrics preference follows Save and Cancel");
}

static void checkArtwork(MPlayerAppDelegate* delegate)
{
    check(delegate.artworkView.image != nil, @"Selected track has cover artwork");
    [delegate.window.contentView layoutSubtreeIfNeeded];
    NSView* view = delegate.artworkView;
    NSBitmapImageRep* bitmap = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:bitmap];
    NSColor* center = [[bitmap colorAtX:bitmap.pixelsWide / 2 y:bitmap.pixelsHigh / 2]
        colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    check(center.redComponent > 0.8 && center.greenComponent < 0.4 && center.blueComponent < 0.4,
          [NSString stringWithFormat:@"Cover artwork actually renders in the image view: %@, bounds %@",
              center, NSStringFromRect(view.bounds)]);
}

static NSURL* prepareArtworkTrack(MPlayerAppDelegate* delegate)
{
    NSURL* directory = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSError* error = nil;
    check([NSFileManager.defaultManager createDirectoryAtURL:directory
        withIntermediateDirectories:NO attributes:nil error:&error], @"Create artwork test fixture");
    NSString* rawPath = [directory URLByAppendingPathComponent:@"cover.raw"].path;
    check([[NSMutableData dataWithLength:32000] writeToFile:rawPath atomically:YES], @"Create PCM fixture");
    NSString* path = [directory URLByAppendingPathComponent:@"cover.wav"].path;
    NSData* wave = waveDataForRaw(rawPath, 16000, 1, 16, &error);
    check([wave writeToFile:path atomically:YES], @"Create WAV fixture");
    NSImage* cover = [NSImage imageWithSize:NSMakeSize(32, 32) flipped:NO
        drawingHandler:^BOOL(NSRect rect) {
            [[NSColor colorWithSRGBRed:1 green:0 blue:0 alpha:1] setFill];
            NSRectFill(rect);
            return YES;
        }];
    NSData* png = [[NSBitmapImageRep imageRepWithData:cover.TIFFRepresentation]
        representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    check(writeTags(path, @"Artwork fixture", nil, nil, png, &error), @"Embed cover artwork in WAV");
    MPlayerTrack* original = [[MPlayerTrack alloc] initWithPath:path];
    [delegate readMetadataForTrack:original];
    check(original.artwork != nil, @"Fixture contains readable artwork");
    MPlayerTrack* restored = [MPlayerTrack fromDictionary:original.dictionary];
    check(restored.artwork == nil && !restored.metadataLoaded, @"Restart does not cache artwork in playlist");
    MPlayerPlaylist* playlist = [[MPlayerPlaylist alloc] init];
    [playlist.tracks addObject:restored];
    delegate.selectedPlaylist = playlist;
    [delegate.trackTable reloadData];
    [delegate.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    check(restored.metadataLoaded && delegate.selectedTrack == restored,
          @"Selecting a restored track reloads its metadata");
    checkArtwork(delegate);
    return directory;
}

static NSEvent* volumeKey(unichar key)
{
    NSString* characters = [NSString stringWithCharacters:&key length:1];
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:0 context:nil characters:characters
        charactersIgnoringModifiers:characters isARepeat:NO keyCode:0];
}

static void checkVolume(MPlayerAppDelegate* delegate)
{
    check([delegate.volumeLabel.stringValue isEqualToString:@"75%"], @"Initial volume percentage");
    AVAudioPlayer* original = delegate.player;
    delegate.player = [[AVAudioPlayer alloc] initWithContentsOfURL:
        [NSURL fileURLWithPath:delegate.selectedTrack.filePath] error:nil];
    check(delegate.player != nil, @"Create silent volume test player");
    for (NSInteger percent = 0; percent <= 100; ++percent) {
        delegate.volumeSlider.doubleValue = percent / 100.0;
        [delegate volumeChanged:delegate.volumeSlider];
        check([delegate.volumeLabel.stringValue isEqualToString:
            [NSString stringWithFormat:@"%ld%%", percent]], @"Display every whole volume percentage");
        check(std::abs(delegate.player.volume - percent / 100.0) < 0.000001 &&
              std::abs([NSUserDefaults.standardUserDefaults doubleForKey:kDefaultsVolume] -
                  percent / 100.0) < 0.000001, @"Audio and saved volume match the displayed percentage");
    }
    delegate.volumeSlider.doubleValue = 0;
    [delegate volumeChanged:delegate.volumeSlider];
    for (NSInteger percent = 1; percent <= 100; ++percent) {
        [delegate.volumeSlider keyDown:volumeKey(NSRightArrowFunctionKey)];
        check(std::abs(delegate.volumeSlider.doubleValue - percent / 100.0) < 0.000001,
              @"Every right-arrow step increases volume by exactly 1%");
    }
    [delegate.volumeSlider keyDown:volumeKey(NSUpArrowFunctionKey)];
    check(delegate.volumeSlider.doubleValue == 1, @"Volume cannot exceed 100%");
    for (NSInteger percent = 99; percent >= 0; --percent) {
        [delegate.volumeSlider keyDown:volumeKey(NSLeftArrowFunctionKey)];
        check(std::abs(delegate.volumeSlider.doubleValue - percent / 100.0) < 0.000001,
              @"Every left-arrow step decreases volume by exactly 1%");
    }
    [delegate.volumeSlider keyDown:volumeKey(NSDownArrowFunctionKey)];
    check(delegate.volumeSlider.doubleValue == 0, @"Volume cannot fall below 0%");
    delegate.volumeSlider.doubleValue = 0.50;
    [delegate volumeChanged:delegate.volumeSlider];
    for (NSNumber* amount in @[@1, @7, @-1, @-9]) {
        double before = delegate.volumeSlider.doubleValue;
        CGEventRef event = CGEventCreateScrollWheelEvent(nullptr, kCGScrollEventUnitLine, 1, amount.intValue);
        [delegate.volumeSlider scrollWheel:[NSEvent eventWithCGEvent:event]];
        CFRelease(event);
        double expected = before + (amount.intValue > 0 ? 0.01 : -0.01);
        check(std::abs(delegate.volumeSlider.doubleValue - expected) < 0.000001,
              @"Each scroll event changes volume by 1%, not by wheel delta magnitude");
    }
    check([delegate.volumeSlider accessibilityPerformIncrement] &&
          std::abs(delegate.volumeSlider.doubleValue - 0.51) < 0.000001,
          @"Accessibility increment uses 1%");
    check([delegate.volumeSlider accessibilityPerformDecrement] &&
          std::abs(delegate.volumeSlider.doubleValue - 0.50) < 0.000001,
          @"Accessibility decrement uses 1%");
    delegate.volumeSlider.enabled = NO;
    check(![delegate.volumeSlider accessibilityPerformIncrement] &&
          delegate.volumeSlider.doubleValue == 0.50, @"Disabled slider ignores volume adjustments");
    delegate.volumeSlider.enabled = YES;
    for (NSNumber* value in @[@0.734, @0.736, @0.999, @0.001]) {
        delegate.volumeSlider.doubleValue = value.doubleValue;
        [delegate volumeChanged:delegate.volumeSlider];
        check(std::abs(delegate.volumeSlider.doubleValue - std::round(value.doubleValue * 100) / 100) < 0.000001,
              @"Dragging snaps to whole percentage points");
    }
    delegate.volumeSlider.doubleValue = 0.37;
    [delegate volumeChanged:delegate.volumeSlider];
    [delegate toggleMute:nil];
    check([delegate.volumeLabel.stringValue isEqualToString:@"0%"] && delegate.player.volume == 0,
          @"Muting updates volume display and audio");
    [delegate toggleMute:nil];
    check([delegate.volumeLabel.stringValue isEqualToString:@"37%"] &&
          std::abs(delegate.player.volume - 0.37) < 0.000001, @"Unmuting restores the previous percentage");
    delegate.player = original;
}

static void checkInfoVisibility(MPlayerAppDelegate* delegate)
{
    NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
    MPlayerTrack* track = delegate.selectedTrack;
    NSString* path = [track.filePath.stringByDeletingPathExtension stringByAppendingPathExtension:@"lrc"];
    check([@"[00:00.00]Visibility test\n[00:00.30]Second line\n"
        writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil], @"Create lyrics visibility fixture");
    [delegate refreshTrackInformation];
    check(!delegate.infoDetails.hidden && !delegate.lyricsScroll.hidden && !delegate.artworkView.hidden,
          @"Information, available lyrics and artwork are shown by default");
    check(delegate.showInfoMenuItem.state == NSControlStateValueOn &&
          delegate.showLyricsMenuItem.state == NSControlStateValueOn, @"View menu reflects visibility preferences");
    CGFloat metadataWidth = NSWidth(delegate.infoTitle.frame);
    [NSApp sendAction:delegate.showLyricsMenuItem.action to:delegate.showLyricsMenuItem.target
        from:delegate.showLyricsMenuItem];
    check(delegate.lyricsScroll.hidden && delegate.showLyricsMenuItem.state == NSControlStateValueOff,
          @"View menu hides lyrics");
    check(NSWidth(delegate.infoTitle.frame) > metadataWidth + 200,
          [NSString stringWithFormat:@"Hiding lyrics releases their width to file information: %.2f -> %.2f, details %@",
              metadataWidth, NSWidth(delegate.infoTitle.frame), NSStringFromRect(delegate.infoDetails.frame)]);
    [delegate.infoToggleButton performClick:nil];
    [delegate.window.contentView layoutSubtreeIfNeeded];
    check(delegate.infoDetails.hidden && !delegate.playbackControls.hiddenOrHasHiddenAncestor,
          @"Folding hides file information but leaves playback controls visible");
    check(!delegate.volumeLabel.hiddenOrHasHiddenAncestor &&
          [delegate.volumeLabel.stringValue isEqualToString:@"37%"], @"Volume percentage remains visible when folded");
    check(std::abs(NSHeight(delegate.playbackControls.superview.frame) - 104) <= 1 &&
          std::abs(NSHeight(delegate.playbackControls.frame) - 104) <= 1,
          @"Folded information panel takes only the playback-controls height");
    check(delegate.showInfoMenuItem.state == NSControlStateValueOff &&
          [delegate.infoToggleButton.toolTip isEqualToString:@"Show file information"],
          @"Menu and chevron offer to restore folded information");
    [delegate.window setContentSize:NSMakeSize(1100, 900)];
    [delegate.window.contentView layoutSubtreeIfNeeded];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    check(std::abs(NSHeight(delegate.playbackControls.superview.frame) - 104) <= 1,
          @"Window resizing keeps the folded panel compact");
    [defaults synchronize];
    NSTask* child = [[NSTask alloc] init];
    child.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]];
    child.arguments = @[@"--check-visibility-persisted"];
    check([child launchAndReturnError:nil], @"Launch visibility preference restart test");
    [child waitUntilExit];
    check(child.terminationStatus == 0, @"Info and lyrics visibility survive a new process");
    [NSApp sendAction:delegate.showInfoMenuItem.action to:delegate.showInfoMenuItem.target
        from:delegate.showInfoMenuItem];
    check(!delegate.infoDetails.hidden && delegate.lyricsScroll.hidden &&
          NSHeight(delegate.playbackControls.superview.frame) >= 230,
          @"Unfolding restores file information without changing the lyrics preference");
    [delegate toggleLyrics:nil];
    check(!delegate.lyricsScroll.hidden, @"Lyrics can be restored independently");
    NSString* directory = track.filePath.stringByDeletingLastPathComponent;
    NSString* noCoverPath = [directory stringByAppendingPathComponent:@"without-cover.wav"];
    NSData* audio = waveDataForRaw([directory stringByAppendingPathComponent:@"cover.raw"], 16000, 1, 16, nullptr);
    check([audio writeToFile:noCoverPath atomically:YES], @"Create audio file without embedded artwork");
    MPlayerTrack* withoutCover = [[MPlayerTrack alloc] initWithPath:noCoverPath];
    delegate.selectedTrack = withoutCover;
    [delegate refreshTrackInformation];
    check(delegate.artworkView.hidden && delegate.artworkWidth.constant == 0 &&
          std::abs(NSMinX([delegate.infoTitle alignmentRectForFrame:delegate.infoTitle.frame]) - 14) <= 1,
          @"Songs without artwork have no black block or reserved artwork gap");
    delegate.selectedTrack = track;
    [delegate refreshTrackInformation];
    check(!delegate.artworkView.hidden && delegate.artworkWidth.constant == 98,
          @"Switching back restores available cover artwork");
    checkArtwork(delegate);
    MPlayerTrack* withoutLyrics = [[MPlayerTrack alloc] initWithPath:
        [track.filePath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"no-lyrics.wav"]];
    withoutLyrics.metadataLoaded = YES;
    delegate.selectedTrack = withoutLyrics;
    [delegate refreshTrackInformation];
    check(delegate.lyricsScroll.hidden && delegate.showLyricsMenuItem.state == NSControlStateValueOn,
          @"Songs without lyrics do not reserve a blank lyrics panel or change the user's preference");
    delegate.selectedTrack = track;
    [delegate refreshTrackInformation];
}

static void checkLyricCentering(MPlayerAppDelegate* delegate)
{
    NSMutableString* lyrics = [NSMutableString string];
    for (NSInteger index = 0; index < 100; ++index) {
        NSString* words = index == 30 ? @"" : [NSString stringWithFormat:@"Line %ld", index];
        if (index == 50) words = [words stringByPaddingToLength:350 withString:@" wrapped text" startingAtIndex:0];
        [lyrics appendFormat:@"[00:00.%02ld]%@\n", index, words];
    }
    NSString* path = [delegate.playingTrack.filePath.stringByDeletingPathExtension
        stringByAppendingPathExtension:@"lrc"];
    check([lyrics writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil],
          @"Create long synchronized lyrics");
    [delegate loadLyricsForTrack:delegate.playingTrack];
    for (NSNumber* target in @[@40, @41, @42, @20, @50, @30, @70, @0, @99]) {
        NSInteger index = target.integerValue;
        delegate.player.currentTime = (index + 0.5) / 100.0;
        [delegate positionTick:nil];
        check(delegate.currentLyric == index, @"Seeking selects the expected lyric");
        NSTextView* view = delegate.lyricsView;
        NSLayoutManager* layout = view.layoutManager;
        [layout ensureLayoutForTextContainer:view.textContainer];
        NSUInteger location = 0;
        for (NSInteger line = 0; line < index; ++line) {
            location += [delegate.lyricLines[line][@"text"] length] + 1;
        }
        NSRange characters = NSMakeRange(location, std::max<NSUInteger>(1,
            [delegate.lyricLines[index][@"text"] length]));
        NSRect lineRect = [layout boundingRectForGlyphRange:
            [layout glyphRangeForCharacterRange:characters actualCharacterRange:nullptr]
            inTextContainer:view.textContainer];
        if (index == 50) {
            check(NSHeight(lineRect) > [layout defaultLineHeightForFont:view.font] * 1.5,
                  @"Centering test covers lyrics wrapped across multiple visual lines");
        }
        CGFloat lineCenter = NSMidY(lineRect) + view.textContainerOrigin.y;
        NSRect visible = delegate.lyricsScroll.contentView.bounds;
        CGFloat maximum = std::max(0.0, NSHeight(view.bounds) - NSHeight(visible));
        CGFloat expected = std::clamp(lineCenter - NSHeight(visible) / 2, 0.0, maximum);
        check(std::abs(NSMinY(visible) - expected) <= 1,
              [NSString stringWithFormat:@"Lyric %ld stays centered (including wrapping and end clamping): offset %.2f, expected %.2f",
                  index, NSMinY(visible), expected]);
        if (index == 40 || index == 41 || index == 42) {
            check(std::abs(lineCenter - NSMidY(visible)) <= 1, @"Successive lyric lines remain in the viewport middle");
        }
    }
    delegate.player.currentTime = 0.405;
    [delegate positionTick:nil];
    [delegate.window setContentSize:NSMakeSize(1100, 900)];
    [delegate.window.contentView layoutSubtreeIfNeeded];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    NSTextView* view = delegate.lyricsView;
    NSRange characters = [view.string rangeOfString:@"Line 40\n"];
    NSRect line = [view.layoutManager boundingRectForGlyphRange:
        [view.layoutManager glyphRangeForCharacterRange:characters actualCharacterRange:nullptr]
        inTextContainer:view.textContainer];
    check(std::abs(NSMidY(line) + view.textContainerOrigin.y -
        NSMidY(delegate.lyricsScroll.contentView.bounds)) <= 1,
        @"Resizing keeps the unchanged highlighted line centered");
}

static void checkPlaybackSelection(MPlayerAppDelegate* delegate, NSURL* directory)
{
    check(!delegate.nowPlayingButton.enabled, @"Now-playing navigation is disabled without a track");
    [delegate showPlayingTrack:nil];
    MPlayerTrack* playing = delegate.selectedTrack;
    NSString* playingLyrics = [playing.filePath.stringByDeletingPathExtension
        stringByAppendingPathExtension:@"lrc"];
    check([@"[00:00.00]Playing first\n[00:00.30]Playing second\n[00:00.60]Playing third\n"
        writeToFile:playingLyrics atomically:YES encoding:NSUTF8StringEncoding error:nil],
        @"Create playing lyrics");
    NSString* previewPath = [directory URLByAppendingPathComponent:@"preview.wav"].path;
    check([NSFileManager.defaultManager copyItemAtPath:playing.filePath toPath:previewPath error:nil],
          @"Create preview track");
    check([@"[00:00.00]Preview first\n[00:00.30]Preview second\n[00:00.60]Preview third\n"
        writeToFile:[directory URLByAppendingPathComponent:@"preview.lrc"].path
        atomically:YES encoding:NSUTF8StringEncoding error:nil], @"Create preview lyrics");
    MPlayerTrack* preview = [[MPlayerTrack alloc] initWithPath:previewPath];
    [delegate readMetadataForTrack:preview];
    preview.title = @"Preview track";
    MPlayerPlaylist* playlist = delegate.selectedPlaylist;
    [playlist.tracks addObject:preview];
    MPlayerPlaylist* other = [[MPlayerPlaylist alloc] init];
    [other.tracks addObject:preview];
    [delegate.playlists addObjectsFromArray:@[playlist, other]];
    [delegate.playlistTable reloadData];
    [delegate.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    check([delegate.lyricsView.string hasPrefix:@"Playing first"] && delegate.currentLyric == -1,
          @"Lyrics are unhighlighted before playback starts");
    delegate.player = [[AVAudioPlayer alloc] initWithContentsOfURL:
        [NSURL fileURLWithPath:playing.filePath] error:nil];
    check(delegate.player != nil, @"Create deterministic playback clock without playing audio");
    [delegate.player prepareToPlay];
    delegate.player.currentTime = 0.45;
    delegate.playingTrack = playing;
    delegate.playingPlaylist = playlist;
    [delegate updatePlaybackUI];
    [delegate.trackTable reloadData];
    [delegate.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [delegate.window makeFirstResponder:delegate.trackTable];
    [delegate.window.contentView layoutSubtreeIfNeeded];
    NSTableRowView* selectedRow = [delegate.trackTable rowViewAtRow:0 makeIfNecessary:YES];
    selectedRow.emphasized = YES;
    for (NSInteger column = 0; column < delegate.trackTable.numberOfColumns; ++column) {
        NSTableCellView* cell = [delegate.trackTable viewAtColumn:column row:0 makeIfNecessary:YES];
        check(cell.backgroundStyle == NSBackgroundStyleEmphasized &&
              [cell.textField.textColor isEqual:NSColor.alternateSelectedControlTextColor],
              [NSString stringWithFormat:@"AppKit automatically applies readable text to the selected playing row: selected %d, emphasized %d, row style %ld, cell style %ld, color %@",
                  selectedRow.selected, selectedRow.emphasized, selectedRow.interiorBackgroundStyle,
                  cell.backgroundStyle, cell.textField.textColor]);
    }
    check(delegate.currentLyric == 1, @"Playing track follows playback time");
    check(delegate.nowPlayingButton.enabled && delegate.nowPlayingButton.target == delegate &&
          delegate.nowPlayingButton.action == @selector(showPlayingTrack:), @"Playing title is clickable");
    [delegate.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    check(delegate.selectedTrack == preview && [delegate.infoTitle.stringValue isEqualToString:@"Preview track"],
          @"Selecting another file still updates its information");
    check([delegate.lyricsView.string hasPrefix:@"Preview first"] && delegate.currentLyric == -1,
          @"Preview shows its own lyrics without highlighting");
    NSAttributedString* previewText = [delegate.lyricsView.textStorage copy];
    NSPoint previewScroll = delegate.lyricsScroll.contentView.bounds.origin;
    delegate.player.currentTime = 0.75;
    [delegate positionTick:nil];
    check(delegate.currentLyric == -1 && [delegate.lyricsView.textStorage isEqualToAttributedString:previewText],
          @"Playback ticks do not move the preview highlight");
    check(NSEqualPoints(previewScroll, delegate.lyricsScroll.contentView.bounds.origin),
          @"Playback ticks do not scroll another song's preview lyrics");
    AVAudioPlayer* player = delegate.player;
    [delegate.nowPlayingButton performClick:nil];
    check(delegate.selectedTrack == playing && delegate.trackTable.selectedRow == 0 &&
          [delegate.infoTitle.stringValue isEqualToString:playing.title], @"Click restores playing file information");
    check(delegate.currentLyric == 2 && [delegate.lyricsView.string hasPrefix:@"Playing first"],
          @"Click resumes lyrics at the current playback position");
    check(delegate.player == player && std::abs(player.currentTime - 0.75) < 0.01,
          @"Returning to the playing file does not restart playback");
    [delegate.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 2)]
                    byExtendingSelection:NO];
    [delegate.nowPlayingButton performClick:nil];
    check(delegate.trackTable.selectedRowIndexes.count == 1, @"Click clears any multi-selection");
    [delegate.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    check(delegate.selectedPlaylist == other && delegate.selectedTrack == preview && delegate.currentLyric == -1,
          @"Browsing another playlist does not synchronize its lyrics");
    [delegate.nowPlayingButton performClick:nil];
    check(delegate.selectedPlaylist == playlist && delegate.selectedTrack == playing &&
          delegate.playlistTable.selectedRow == 0 && delegate.currentLyric == 2 &&
          delegate.window.firstResponder == delegate.trackTable,
          @"Click returns across playlists, focuses the playing file and resumes lyrics");
    checkLyricCentering(delegate);
    [delegate.trackTable deselectAll:nil];
    [delegate positionTick:nil];
    check(delegate.lyricsView.string.length == 0 && delegate.lyricLines.count == 0,
          @"Clearing selection cannot restore stale lyrics on a timer tick");
    delegate.player = nil;
    delegate.playingTrack = nil;
    delegate.playingPlaylist = nil;
    [delegate updatePlaybackUI];
    check(!delegate.nowPlayingButton.enabled, @"Now-playing navigation disables when playback has no track");
}

static void checkPlaylistMemory(MPlayerAppDelegate* delegate, NSURL* directory)
{
    NSString* source = [directory URLByAppendingPathComponent:@"cover.wav"].path;
    MPlayerPlaylist* first = [[MPlayerPlaylist alloc] init];
    MPlayerPlaylist* second = [[MPlayerPlaylist alloc] init];
    for (NSInteger index = 0; index < 3; ++index) {
        NSString* path = [directory URLByAppendingPathComponent:
            [NSString stringWithFormat:@"memory%ld.wav", index]].path;
        check([NSFileManager.defaultManager copyItemAtPath:source toPath:path error:nil],
              @"Create playlist memory fixture");
        [first.tracks addObject:[[MPlayerTrack alloc] initWithPath:path]];
        [second.tracks addObject:[[MPlayerTrack alloc] initWithPath:path]];
    }
    NSArray<MPlayerPlaylist*>* previous = [delegate.playlists copy];
    double volume = delegate.volumeSlider.doubleValue;
    delegate.volumeSlider.doubleValue = 0;
    [delegate.playlistMemory removeAllObjects];
    [delegate.playlists setArray:@[first, second]];
    [delegate.playlistTable reloadData];
    [delegate.playlistTable deselectAll:nil];
    [delegate.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    check(delegate.selectedTrack == first.tracks[0], @"A playlist without memory selects its first file");
    [delegate.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:2] byExtendingSelection:NO];
    [delegate playTrack:first.tracks[2] playlist:first];
    delegate.player.currentTime = 0.3;
    [delegate positionTick:nil];
    [delegate playPause:nil];
    check(!delegate.player.isPlaying, @"Pause the remembered file");
    [delegate.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    check(delegate.selectedTrack == second.tracks[0], @"Another playlist keeps its own selection");
    [delegate.trackTable selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    [delegate.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    check(delegate.selectedTrack == first.tracks[2] && delegate.trackTable.selectedRow == 2,
          @"Switching back reselects the playlist's remembered file");
    [delegate.playlistTable selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    check(delegate.selectedTrack == second.tracks[1] && delegate.trackTable.selectedRow == 1,
          @"Switching back to the other playlist reselects its file");
    NSArray* saved = [NSUserDefaults.standardUserDefaults arrayForKey:kDefaultsPlaylistMemory];
    NSDictionary* firstSaved = [delegate recallPlaylist:first.identifier];
    check(saved.count == 2 && [saved[0][@"Playlist"] isEqualToString:second.identifier] &&
          [firstSaved[@"Track"] isEqualToString:first.tracks[2].identifier] &&
          std::abs([firstSaved[@"Position"] doubleValue] - 0.3) < 0.05,
          @"Playlist memory saves each playlist's file and playback position");

    [delegate.player stop];
    delegate.player = nil;
    delegate.playingTrack = nil;
    delegate.playingPlaylist = nil;
    delegate.playlistMemory = nil;
    check([[delegate recallPlaylist:first.identifier][@"Track"] isEqualToString:first.tracks[2].identifier],
          @"Playlist memory reloads from settings");
    [delegate playTrack:first.tracks[2] playlist:first];
    check(delegate.player.currentTime >= 0.29 && delegate.player.currentTime < 0.9 &&
          [delegate.statusLabel.stringValue hasPrefix:@"Resuming"],
          @"Playing the remembered file resumes from its saved position");
    [delegate playTrack:first.tracks[2] playlist:first];
    check(delegate.player.currentTime < 0.2, @"Replaying the open file starts from the beginning");
    [delegate stop:nil];
    check([[delegate recallPlaylist:first.identifier][@"Position"] doubleValue] == 0,
          @"Stop resets the remembered position");

    [NSUserDefaults.standardUserDefaults setObject:@[
        @{@"Playlist": first.identifier, @"Track": @"a", @"Position": @(-1)},
        @{@"Playlist": first.identifier, @"Track": @"b", @"Position": @1},
        @{@"Playlist": @"", @"Track": @"c", @"Position": @1},
        @"invalid"
    ] forKey:kDefaultsPlaylistMemory];
    delegate.playlistMemory = nil;
    check(delegate.playlistMemory.count == 1 &&
          [[delegate recallPlaylist:first.identifier][@"Position"] doubleValue] == 0,
          @"Invalid playlist memory entries are dropped or clamped");
    for (NSInteger index = 0; index < 205; ++index) {
        [delegate rememberPlaylist:NSUUID.UUID.UUIDString track:@"track" position:index];
    }
    check(delegate.playlistMemory.count == kMaxPlaylistMemory &&
          [delegate.playlistMemory[0][@"Position"] doubleValue] == 204,
          @"Playlist memory keeps the 200 most recent playlists");
    [delegate rememberPlaylist:second.identifier track:@"track" position:1];
    [delegate forgetPlaylist:second.identifier];
    check([delegate recallPlaylist:second.identifier] == nil, @"Deleted playlists are forgotten");

    [delegate.positionTimer invalidate];
    delegate.positionTimer = nil;
    delegate.player = nil;
    delegate.playingTrack = nil;
    delegate.playingPlaylist = nil;
    [delegate.playlistMemory removeAllObjects];
    [delegate saveSettings];
    delegate.volumeSlider.doubleValue = volume;
    [delegate.playlists setArray:previous];
    [delegate.playlistTable reloadData];
    [delegate updatePlaybackUI];
}

int main(int argc, const char* argv[])
{
    @autoreleasepool {
        NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
        NSString* domain = NSBundle.mainBundle.bundleIdentifier ?: NSProcessInfo.processInfo.processName;
        if (argc == 2 && strcmp(argv[1], "--check-persisted") == 0) {
            check([[defaults stringForKey:kDefaultsTheme] isEqualToString:@"Dark"], @"Persisted theme");
            check([[defaults stringForKey:kDefaultsAccent] isEqualToString:@"Grey"], @"Persisted scheme");
            check([defaults integerForKey:kDefaultsRawRate] == 48000, @"Persisted raw format");
            check(std::abs([defaults doubleForKey:kDefaultsVolume] - 0.37) < 0.000001, @"Persisted volume percentage");
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "--check-visibility-persisted") == 0) {
            check(![defaults boolForKey:kDefaultsInfoExpanded] &&
                  ![defaults boolForKey:kDefaultsShowLyrics], @"Persisted info and lyrics visibility");
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
            MPlayerAppDelegate* restored = [[MPlayerAppDelegate alloc] init];
            [restored registerDefaults];
            [restored buildMenus];
            [restored buildWindow];
            [restored.window.contentView layoutSubtreeIfNeeded];
            check(restored.infoDetails.hidden && restored.lyricsScroll.hidden &&
                  std::abs(NSHeight(restored.playbackControls.superview.frame) - 104) <= 1,
                  @"Restart restores compact controls-only layout");
            return 0;
        }
        [defaults removePersistentDomainForName:domain];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        MPlayerAppDelegate* delegate = [[MPlayerAppDelegate alloc] init];
        delegate.playlists = [NSMutableArray array];
        [delegate registerDefaults];
        [delegate buildMenus];
        [delegate buildWindow];
        [delegate.window makeKeyAndOrderFront:nil];
        check(NSApp.appearance == nil, @"Default follows system");
        check([delegate.rawStatusButton.title isEqualToString:@"Raw 16000 Hz | Mono | 16-bit"],
              @"Initial raw status");
        check(delegate.rawStatusButton.target == delegate &&
              delegate.rawStatusButton.action == @selector(showSettings:), @"Clickable raw status");
        check(delegate.volumeSlider.doubleValue == 0.75, @"Volume preserved by themed slider");
        check(delegate.positionSlider.maxValue == 1, @"Seek range preserved");
        check(delegate.volumeSlider.target == delegate &&
              delegate.volumeSlider.action == @selector(volumeChanged:), @"Volume action preserved");
        check(delegate.positionSlider.target == delegate &&
              delegate.positionSlider.action == @selector(positionChanged:), @"Seek action preserved");
        editSettings(delegate, 0, 0, YES, NO);
        check([defaults integerForKey:kDefaultsRawRate] == 16000, @"Save without editing raw sample rate");

        NSURL* fixture = prepareArtworkTrack(delegate);
        checkVolume(delegate);
        NSMenuItem* helpItem = [NSApp.helpMenu itemWithTitle:@"MPlayer Help"];
        check(helpItem.action == @selector(showHelp:) && [helpItem.keyEquivalent isEqualToString:@"?"],
              @"Help menu opens MPlayer Help with Command-?");
        [NSApp sendAction:helpItem.action to:helpItem.target from:helpItem];
        NSWindow* helpWindow = wavedsp::OpenHelpWindow();
        NSTextView* helpText = (NSTextView*)helpWindow.firstResponder;
        check(helpWindow.visible && [helpText.string containsString:libraryDirectory().stringByAbbreviatingWithTildeInPath] &&
              [helpText.string containsString:@"Reveal in Finder"] && ![helpText.string containsString:@"Ctrl"],
              @"Help shows the Mac text with the library folder");
        check([[helpText.textStorage attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:nil]
                  isEqual:accentColor()], @"Help title uses the colour scheme");
        [helpWindow close];
        NSArray<NSColor*>* colors = @[NSColor.systemBlueColor, NSColor.systemGreenColor,
            NSColor.systemRedColor, NSColor.systemPurpleColor, NSColor.systemGrayColor];
        for (NSInteger theme = 0; theme < 3; ++theme) {
            for (NSInteger accent = 0; accent < 5; ++accent) {
                editSettings(delegate, theme, accent, YES);
                check([[defaults stringForKey:kDefaultsTheme] isEqualToString:themeNames()[theme]],
                      @"Save selected theme");
                check([[defaults stringForKey:kDefaultsAccent] isEqualToString:accentNames()[accent]],
                      @"Save selected scheme");
                if (theme == 0) check(NSApp.appearance == nil, @"Follow system clears override");
                else check([NSApp.appearance.name isEqualToString:theme == 1
                    ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua], @"Explicit theme applied");
                for (NSInteger dark = 0; dark < 2; ++dark) {
                    NSAppearance* appearance = [NSAppearance appearanceNamed:dark
                        ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
                    NSColor* expected = colors[accent];
                    [appearance performAsCurrentDrawingAppearance:^{
                        NSColor* color = [accentColor() colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                        NSColor* resolved = [expected colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                        check([color isEqual:resolved], @"Scheme uses saturated native accent");
                        check([[delegate.playButton.contentTintColor colorUsingColorSpace:
                            NSColorSpace.sRGBColorSpace] isEqual:color], @"Buttons use the selected accent");
                        MPlayerTableRowView* row = [[MPlayerTableRowView alloc]
                            initWithFrame:NSMakeRect(0, 0, 100, 46)];
                        row.selected = YES;
                        row.emphasized = YES;
                        check(row.interiorBackgroundStyle == NSBackgroundStyleEmphasized,
                              @"Solid selection uses contrasting text");
                        NSBitmapImageRep* bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil
                            pixelsWide:100 pixelsHigh:46 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
                            isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
                        [NSGraphicsContext saveGraphicsState];
                        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
                        [row drawSelectionInRect:row.bounds];
                        [delegate.playButton.contentTintColor setFill];
                        NSRectFill(NSMakeRect(0, 0, 10, 46));
                        [NSGraphicsContext restoreGraphicsState];
                        NSColor* fill = [[bitmap colorAtX:50 y:23]
                            colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                        NSColor* buttonFill = [[bitmap colorAtX:5 y:23]
                            colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                        check(fill.alphaComponent > 0.99 && [fill isEqual:buttonFill],
                              @"Selection renders the same solid color as buttons");
                        MPlayerTrack* previousPlaying = delegate.playingTrack;
                        delegate.playingTrack = delegate.selectedTrack;
                        for (NSTableColumn* column in delegate.trackTable.tableColumns) {
                            MPlayerTrackCellView* cell = (MPlayerTrackCellView*)[delegate
                                tableView:delegate.trackTable viewForTableColumn:column row:0];
                            check(cell.playing, @"Playing style applies to every file column");
                            cell.backgroundStyle = NSBackgroundStyleNormal;
                            check([[cell.textField.textColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace]
                                isEqual:color], @"Unselected playing file retains accent text");
                            cell.backgroundStyle = NSBackgroundStyleEmphasized;
                            check([cell.textField.textColor isEqual:NSColor.alternateSelectedControlTextColor],
                                  @"Selected playing file uses contrasting selection text, not accent text");
                            cell.playing = NO;
                            check([cell.textField.textColor isEqual:NSColor.alternateSelectedControlTextColor],
                                  @"Selection text remains readable when playback moves elsewhere");
                            cell.backgroundStyle = NSBackgroundStyleNormal;
                            check([cell.textField.textColor isEqual:NSColor.labelColor],
                                  @"Deselected nonplaying file restores normal text");
                            cell.playing = YES;
                            check([[cell.textField.textColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace]
                                isEqual:color], @"Playing accent returns after deselection or focus change");
                        }
                        delegate.playingTrack = previousPlaying;
                    }];
                }
                checkArtwork(delegate);
                check([delegate.rawStatusButton.title isEqualToString:@"Raw 48000 Hz | Stereo | 24-bit"],
                      @"Raw status updates after saving settings");
                check([delegate.statusLabel.stringValue isEqualToString:@"Settings saved"],
                      @"Transient message remains separate");
            }
        }
        editSettings(delegate, 1, 1, NO);
        check([[defaults stringForKey:kDefaultsTheme] isEqualToString:@"Dark"] &&
              [[defaults stringForKey:kDefaultsAccent] isEqualToString:@"Grey"], @"Cancel preserves settings");
        [defaults synchronize];
        NSTask* child = [[NSTask alloc] init];
        child.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]];
        child.arguments = @[@"--check-persisted"];
        NSError* error = nil;
        check([child launchAndReturnError:&error], error.localizedDescription ?: @"Launch persistence test");
        [child waitUntilExit];
        check(child.terminationStatus == 0, @"Preferences survive a new process");
        checkInfoVisibility(delegate);
        checkPlaybackSelection(delegate, fixture);
        checkPlaylistMemory(delegate, fixture);
        [NSFileManager.defaultManager removeItemAtURL:fixture error:nil];

        [delegate.window setContentSize:NSMakeSize(900, 620)];
        delegate.statusLabel.stringValue = [@"Long playback message " stringByPaddingToLength:500
            withString:@"long " startingAtIndex:0];
        [delegate.window.contentView layoutSubtreeIfNeeded];
        check(NSMinX(delegate.volumeLabel.frame) >= NSMaxX(delegate.volumeSlider.frame) + 4 &&
              NSMinX(delegate.modePopup.frame) >= NSMaxX(delegate.volumeLabel.frame) + 8 &&
              NSMinX(delegate.muteButton.frame) >= 0 &&
              NSMaxX(delegate.modePopup.frame) <= NSWidth(delegate.playbackControls.bounds),
              @"Volume slider, percentage and playback mode fit at the minimum window width");
        check(NSMaxX(delegate.rawStatusButton.frame) <= NSWidth(delegate.window.contentView.bounds),
              @"Raw status fits minimum window width");
        check(NSMaxX(delegate.statusLabel.frame) < NSMinX(delegate.rawStatusButton.frame),
              @"Long status messages do not overlap raw format");
        check(NSWidth(delegate.rawStatusButton.frame) >= delegate.rawStatusButton.intrinsicContentSize.width,
              @"Raw format is not truncated");
        check([[delegate tableView:delegate.trackTable rowViewForRow:0]
            isKindOfClass:MPlayerTableRowView.class], @"Table selections use the selected scheme");
        [defaults removePersistentDomainForName:domain];
        NSLog(@"PASS: all 15 theme/scheme combinations, solid selections, restored cover artwork, Save/Cancel, restart persistence, sliders, raw status, playback-selection lyrics and per-playlist memory");
    }
    return 0;
}
