// SlideCutPlus — touch the space key, slide to a letter, release → editing shortcut.
// Clean-room rewrite of SlideCut (r_plus) targeting iOS 15+.

#import "Tweak.h"

#pragma mark - State

static NSDictionary<NSString *, NSNumber *> *SCPKeyMap;

// touchUUIDs of keyboard touches that went down on the space key.
static NSMutableSet<NSUUID *> *gSpaceTouches;

#pragma mark - Key helpers

static BOOL SCPIsSpaceKey(UIKBTree *key) {
    if (!key) return NO;
    NSString *name = [key unhashedName];
    if ([name isEqualToString:@"Space-Key"] || [name isEqualToString:@"Unlabeled-Space-Key"]) return YES;
    return [[key representedString] isEqualToString:@" "];
}

static SCPAction SCPActionForKey(UIKBTree *key) {
    if (!key || SCPIsSpaceKey(key)) return SCPActionNone;

    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if ([key representedString]) [candidates addObject:[key representedString]];
    if ([key variantDisplayString]) [candidates addObject:[key variantDisplayString]];
    if ([key displayString]) [candidates addObject:[key displayString]];
    id represented = [key properties][@"KBrepresentedString"];
    if ([represented isKindOfClass:[NSString class]]) [candidates addObject:represented];

    for (NSString *candidate in candidates) {
        NSNumber *action = SCPKeyMap[candidate.lowercaseString];
        if (action) return (SCPAction)action.integerValue;
    }
    return SCPActionNone;
}

#pragma mark - Text helpers

static UIKeyboardImpl *SCPKeyboardImpl(void) {
    return [%c(UIKeyboardImpl) activeInstance] ?: [%c(UIKeyboardImpl) sharedInstance];
}

static id SCPDelegate(UIKeyboardImpl *impl) {
    return [impl delegateAsResponder] ?: [impl inputDelegate];
}

static BOOL SCPIsWebView(id delegate) {
    return [delegate isKindOfClass:%c(WKContentView)];
}

static BOOL SCPWebCommand(id delegate, NSString *command) {
    if (![delegate respondsToSelector:@selector(executeEditCommandWithCallback:)]) return NO;
    [delegate executeEditCommandWithCallback:command];
    return YES;
}

// WebCore editing command, falling back to the private UITextInput `_move…:withHistory:` method.
static void SCPWebMove(id delegate, NSString *command, SEL fallback, void (^move)(void)) {
    if (SCPWebCommand(delegate, command)) return;
    if ([delegate respondsToSelector:fallback]) move();
}

// Letters (including Vietnamese with combining marks), digits and underscore.
static NSCharacterSet *SCPWordCharacters(void) {
    static NSCharacterSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *characters = [NSMutableCharacterSet alphanumericCharacterSet];
        [characters formUnionWithCharacterSet:[NSCharacterSet nonBaseCharacterSet]];
        [characters addCharactersInString:@"_"];
        set = [characters copy];
    });
    return set;
}

static BOOL SCPIsTextInput(id delegate) {
    return [delegate conformsToProtocol:@protocol(UITextInput)];
}

static NSString *SCPSelectedText(id delegate) {
    NSString *text = nil;
    if (SCPIsTextInput(delegate)) {
        UITextRange *range = [delegate selectedTextRange];
        if (range && !range.isEmpty) text = [delegate textInRange:range];
    }
    if (!text.length && SCPIsWebView(delegate) && [delegate respondsToSelector:@selector(selectedText)]) {
        text = [delegate selectedText];
    }
    return text;
}

static void SCPReveal(id<UITextInput> delegate) {
    UIFieldEditor *editor = [%c(UIFieldEditor) sharedFieldEditor];
    if ([editor respondsToSelector:@selector(revealSelection)]) [editor revealSelection];
    else if ([editor respondsToSelector:@selector(scrollSelectionToVisible:)]) [editor scrollSelectionToVisible:YES];
    if ([(id)delegate respondsToSelector:@selector(scrollSelectionToVisible:)]) {
        [(id)delegate scrollSelectionToVisible:YES];
    } else if ([(id)delegate isKindOfClass:[UITextView class]]) {
        UITextView *textView = (UITextView *)delegate;
        [textView scrollRangeToVisible:textView.selectedRange];
    }
}

static void SCPSetCaret(id<UITextInput> delegate, UITextPosition *position) {
    if (!position) return;
    UITextRange *range = [delegate textRangeFromPosition:position toPosition:position];
    if (!range) return;
    delegate.selectedTextRange = range;
    SCPReveal(delegate);
}

// Range of the word enclosing the caret, falling back to the nearest word
// in `direction` (UITextStorageDirectionForward / Backward).
static UITextRange *SCPWordRange(id<UITextInput> delegate, UITextStorageDirection direction) {
    id<UITextInputTokenizer> tokenizer = delegate.tokenizer;
    UITextRange *selection = delegate.selectedTextRange;
    if (!tokenizer || !selection) return nil;

    UITextRange *range = [tokenizer rangeEnclosingPosition:selection.start withGranularity:UITextGranularityWord inDirection:(UITextDirection)direction];
    if (range) return range;

    UITextPosition *position;
    if (direction == UITextStorageDirectionBackward) {
        position = [tokenizer positionFromPosition:selection.start toBoundary:UITextGranularityWord inDirection:(UITextDirection)UITextStorageDirectionBackward];
        if (!position) position = [tokenizer positionFromPosition:selection.start toBoundary:UITextGranularityLine inDirection:(UITextDirection)UITextLayoutDirectionUp];
    } else {
        position = [tokenizer positionFromPosition:selection.start toBoundary:UITextGranularityWord inDirection:(UITextDirection)UITextStorageDirectionForward];
        if (!position) position = [tokenizer positionFromPosition:selection.end toBoundary:UITextGranularityLine inDirection:(UITextDirection)UITextLayoutDirectionDown];
    }
    if (!position) return nil;
    return [tokenizer rangeEnclosingPosition:position withGranularity:UITextGranularityWord inDirection:(UITextDirection)direction];
}

static UITextRange *SCPWordRangeAtCaret(id<UITextInput> delegate) {
    UITextRange *selection = delegate.selectedTextRange;
    if (!selection) return nil;
    BOOL insideWord = [delegate.tokenizer isPosition:selection.start withinTextUnit:UITextGranularityWord inDirection:(UITextDirection)UITextLayoutDirectionRight];
    return SCPWordRange(delegate, insideWord ? UITextStorageDirectionForward : UITextStorageDirectionBackward);
}

// Select the word at the caret when nothing is selected. Returns whether a selection exists afterwards.
static BOOL SCPEnsureSelection(id delegate) {
    if (SCPSelectedText(delegate).length) return YES;
    if (SCPIsWebView(delegate)) return SCPWebCommand(delegate, @"selectWord");
    if (!SCPIsTextInput(delegate)) return NO;
    UITextRange *range = SCPWordRangeAtCaret(delegate);
    if (!range || range.isEmpty) return NO;
    [delegate setSelectedTextRange:range];
    return YES;
}

// From the caret back to the start of the previous word (skipping trailing whitespace).
static UITextRange *SCPDeleteWordRange(id<UITextInput> delegate) {
    UITextRange *selection = delegate.selectedTextRange;
    id<UITextInputTokenizer> tokenizer = delegate.tokenizer;
    if (!selection || !tokenizer) return nil;

    UITextPosition *caret = selection.start;
    UITextPosition *position = caret;
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (int i = 0; i < 3; i++) {
        UITextPosition *previous = [tokenizer positionFromPosition:position toBoundary:UITextGranularityWord inDirection:(UITextDirection)UITextStorageDirectionBackward];
        if (!previous || [delegate comparePosition:previous toPosition:position] != NSOrderedAscending) break;
        position = previous;
        NSString *text = [delegate textInRange:[delegate textRangeFromPosition:position toPosition:caret]];
        if ([text stringByTrimmingCharactersInSet:whitespace].length) break;
    }
    if ([delegate comparePosition:position toPosition:caret] == NSOrderedSame) {
        position = [delegate positionFromPosition:caret offset:-1];
        if (!position) return nil;
    }
    return [delegate textRangeFromPosition:position toPosition:caret];
}

// Insert through the keyboard so it (and kbd's input context) stays in sync with the document.
static void SCPInsertText(UIKeyboardImpl *impl, id delegate, NSString *text) {
    if (!text.length) return;
    UIKBInputDelegateManager *manager = [impl respondsToSelector:@selector(inputDelegateManager)] ? [impl inputDelegateManager] : nil;
    if ([manager respondsToSelector:@selector(insertText:)]) [manager insertText:text];
    else if ([impl respondsToSelector:@selector(insertText:)]) [impl insertText:text];
    else if ([delegate respondsToSelector:@selector(insertText:)]) [delegate insertText:text];
}

static BOOL SCPCanPerform(id delegate, SEL action) {
    if (![delegate respondsToSelector:action]) return NO;
    return SCPIsWebView(delegate) || [delegate canPerformAction:action withSender:nil];
}

static void SCPMoveCaret(id delegate, UITextLayoutDirection direction) {
    if (SCPIsWebView(delegate)) {
        switch (direction) {
            case UITextLayoutDirectionRight: {
                SCPWebMove(delegate, @"moveRight", @selector(_moveRight:withHistory:), ^{ [delegate _moveRight:NO withHistory:nil]; });
                break;
            }
            case UITextLayoutDirectionLeft: {
                SCPWebMove(delegate, @"moveLeft", @selector(_moveLeft:withHistory:), ^{ [delegate _moveLeft:NO withHistory:nil]; });
                break;
            }
            case UITextLayoutDirectionUp: {
                SCPWebMove(delegate, @"moveUp", @selector(_moveUp:withHistory:), ^{ [delegate _moveUp:NO withHistory:nil]; });
                break;
            }
            case UITextLayoutDirectionDown: {
                SCPWebMove(delegate, @"moveDown", @selector(_moveDown:withHistory:), ^{ [delegate _moveDown:NO withHistory:nil]; });
                break;
            }
        }
        return;
    }
    if (!SCPIsTextInput(delegate)) return;
    UITextRange *selection = [delegate selectedTextRange];
    BOOL forward = direction == UITextLayoutDirectionRight || direction == UITextLayoutDirectionDown;
    // With a selection, left/right collapse it to the matching edge (standard behaviour).
    if (!selection.isEmpty && (direction == UITextLayoutDirectionLeft || direction == UITextLayoutDirectionRight)) {
        SCPSetCaret(delegate, forward ? selection.end : selection.start);
        return;
    }
    UITextPosition *origin = forward ? selection.end : selection.start;
    SCPSetCaret(delegate, [delegate positionFromPosition:origin inDirection:direction offset:1]);
}

static void SCPMoveToLineBoundary(id delegate, BOOL toEnd) {
    if (SCPIsWebView(delegate)) {
        if (toEnd) SCPWebMove(delegate, @"moveToEndOfLine", @selector(_moveToEndOfLine:withHistory:), ^{ [delegate _moveToEndOfLine:NO withHistory:nil]; });
        else SCPWebMove(delegate, @"moveToBeginningOfLine", @selector(_moveToStartOfLine:withHistory:), ^{ [delegate _moveToStartOfLine:NO withHistory:nil]; });
        return;
    }
    if (!SCPIsTextInput(delegate)) return;
    UITextRange *selection = [delegate selectedTextRange];
    UITextLayoutDirection direction = toEnd ? UITextLayoutDirectionRight : UITextLayoutDirectionLeft;
    UITextPosition *origin = toEnd ? selection.end : selection.start;
    SCPSetCaret(delegate, [[delegate tokenizer] positionFromPosition:origin toBoundary:UITextGranularityLine inDirection:(UITextDirection)direction]);
}

static void SCPMoveToDocumentBoundary(id delegate, BOOL toEnd) {
    if (SCPIsWebView(delegate)) {
        if (toEnd) SCPWebMove(delegate, @"moveToEndOfDocument", @selector(_moveToEndOfDocument:withHistory:), ^{ [delegate _moveToEndOfDocument:NO withHistory:nil]; });
        else SCPWebMove(delegate, @"moveToBeginningOfDocument", @selector(_moveToStartOfDocument:withHistory:), ^{ [delegate _moveToStartOfDocument:NO withHistory:nil]; });
        return;
    }
    if (!SCPIsTextInput(delegate)) return;
    SCPSetCaret(delegate, toEnd ? [delegate endOfDocument] : [delegate beginningOfDocument]);
}

static void SCPMoveByWord(id delegate, BOOL forward) {
    if (SCPIsWebView(delegate)) {
        if (forward) SCPWebMove(delegate, @"moveWordForward", @selector(_moveToEndOfWord:withHistory:), ^{ [delegate _moveToEndOfWord:NO withHistory:nil]; });
        else SCPWebMove(delegate, @"moveWordBackward", @selector(_moveToStartOfWord:withHistory:), ^{ [delegate _moveToStartOfWord:NO withHistory:nil]; });
        return;
    }
    if (!SCPIsTextInput(delegate)) return;

    if (forward) {
        UITextRange *word = SCPWordRange(delegate, UITextStorageDirectionForward);
        if (word) SCPSetCaret(delegate, word.end);
        return;
    }

    // Backward lands right after the previous word's last letter ("abc def xyz|" -> "abc def| xyz"),
    // not at the start of the current word, so a new word can be typed without Telex
    // attaching to the word on the right.
    static const NSInteger kWindow = 4096;
    UITextRange *selection = [delegate selectedTextRange];
    if (!selection) return;
    UITextPosition *caret = selection.start;
    NSInteger length = MIN([delegate offsetFromPosition:[delegate beginningOfDocument] toPosition:caret], kWindow);
    if (length <= 0) return;

    UITextRange *windowRange = [delegate textRangeFromPosition:[delegate positionFromPosition:caret offset:-length] toPosition:caret];
    NSString *text = windowRange ? [delegate textInRange:windowRange] : nil;
    if (!text.length) return;

    NSCharacterSet *wordCharacters = SCPWordCharacters();

    // Skip the word the caret is in (if any), then the whitespace/punctuation before it.
    NSInteger index = (NSInteger)text.length;
    while (index > 0 && [wordCharacters characterIsMember:[text characterAtIndex:index - 1]]) index--;
    while (index > 0 && ![wordCharacters characterIsMember:[text characterAtIndex:index - 1]]) index--;
    SCPSetCaret(delegate, [delegate positionFromPosition:caret offset:index - (NSInteger)text.length]);
}

#pragma mark - Actions

static void SCPPerform(SCPAction action) {
    UIKeyboardImpl *impl = SCPKeyboardImpl();
    id delegate = SCPDelegate(impl);
    if (!delegate) return;
    BOOL web = SCPIsWebView(delegate);

    switch (action) {
        case SCPActionCut:
        case SCPActionCopy: {
            BOOL cut = action == SCPActionCut;
            if (!SCPEnsureSelection(delegate)) break;
            if (SCPCanPerform(delegate, cut ? @selector(cut:) : @selector(copy:))) {
                if (cut) [delegate cut:nil];
                else [delegate copy:nil];
            } else {
                NSString *text = SCPSelectedText(delegate);
                if (!text.length) break;
                [UIPasteboard generalPasteboard].string = text;
                if (cut) [impl deleteBackward];
            }
            break;
        }
        case SCPActionPaste: {
            UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
            // Text is inserted as plain text through the keyboard; paste: is only used for images.
            NSString *text = pasteboard.hasStrings ? pasteboard.string : nil;
            if (text.length) {
                SCPInsertText(impl, delegate, text);
            } else if (pasteboard.hasImages && SCPCanPerform(delegate, @selector(paste:))) {
                [delegate paste:nil];
            }
            break;
        }
        case SCPActionSelectAll:
            if ([delegate respondsToSelector:@selector(selectAll:)]) [delegate selectAll:nil];
            else if (web) SCPWebCommand(delegate, @"selectAll");
            break;
        case SCPActionUndo:
        case SCPActionRedo: {
            BOOL undo = action == SCPActionUndo;
            NSUndoManager *manager = [delegate respondsToSelector:@selector(undoManager)] ? [delegate undoManager] : nil;
            if (manager && (undo ? manager.canUndo : manager.canRedo)) {
                if (undo) [manager undo]; else [manager redo];
            } else if (web) {
                SCPWebCommand(delegate, undo ? @"undo" : @"redo");
            }
            break;
        }
        case SCPActionLineStart:     SCPMoveToLineBoundary(delegate, NO); break;
        case SCPActionLineEnd:       SCPMoveToLineBoundary(delegate, YES); break;
        case SCPActionDocumentStart: SCPMoveToDocumentBoundary(delegate, NO); break;
        case SCPActionDocumentEnd:   SCPMoveToDocumentBoundary(delegate, YES); break;
        case SCPActionSelectWord:
            if (web) {
                if (!SCPWebCommand(delegate, @"selectWord") && [delegate respondsToSelector:@selector(selectWordBackward)]) [delegate selectWordBackward];
            } else {
                SCPEnsureSelection(delegate);
            }
            break;
        case SCPActionMoveLeft:  SCPMoveCaret(delegate, UITextLayoutDirectionLeft); break;
        case SCPActionMoveDown:  SCPMoveCaret(delegate, UITextLayoutDirectionDown); break;
        case SCPActionMoveUp:    SCPMoveCaret(delegate, UITextLayoutDirectionUp); break;
        case SCPActionMoveRight: SCPMoveCaret(delegate, UITextLayoutDirectionRight); break;
        case SCPActionTranslate: {
            // iOS 15+ has the system Translate action; iOS 14 falls back to Look Up.
            BOOL canTranslate = [delegate respondsToSelector:@selector(_translate:)];
            if (!canTranslate && ![delegate respondsToSelector:@selector(_define:)]) break;
            BOOL hadSelection = SCPSelectedText(delegate).length > 0;
            if (!SCPEnsureSelection(delegate)) break;
            void (^show)(void) = ^{
                if (canTranslate) [delegate _translate:nil];
                else [delegate _define:SCPSelectedText(delegate)];
            };
            // WebKit updates the selection asynchronously.
            if (web && !hadSelection) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), show);
            else show();
            break;
        }
        case SCPActionPreviousWord: SCPMoveByWord(delegate, NO); break;
        case SCPActionNextWord:     SCPMoveByWord(delegate, YES); break;
        case SCPActionDeleteWord:
            if (web) {
                if (SCPWebCommand(delegate, @"deleteWordBackward")) break;
                if ([delegate respondsToSelector:@selector(selectWordBackward)]) [delegate selectWordBackward];
                [impl deleteBackward];
                break;
            }
            if (SCPIsTextInput(delegate) && ![delegate selectedTextRange].isEmpty) {
                [impl deleteBackward];
                break;
            }
            if (SCPIsTextInput(delegate)) {
                UITextRange *range = SCPDeleteWordRange(delegate);
                if (!range) break;
                [delegate setSelectedTextRange:range];
                [impl deleteBackward];
            }
            break;
        case SCPActionNone:
            break;
    }
}

#pragma mark - Hooks

%hook UIKeyboardLayoutStar

// iOS 13+ turns UITouches into UIKBTouchState and runs them on the keyboard task queue.
// touchUp:executionContext: is where the released key is sent to the input manager (kbd),
// so this is the only place where the letter can be reliably kept from being typed —
// cancelling at the UITouch level is too late (the touch's phase is already Ended).

- (void)touchDown:(UIKBTouchState *)touch executionContext:(UIKeyboardTaskExecutionContext *)context {
    NSUUID *uuid = [touch touchUUID];
    if (uuid) {
        if (touch.tapCount > 0 && SCPIsSpaceKey([self keyHitTest:[touch locationInView:self]])) [gSpaceTouches addObject:uuid];
        else [gSpaceTouches removeObject:uuid];
    }
    %orig;
}

- (void)touchUp:(UIKBTouchState *)touch executionContext:(UIKeyboardTaskExecutionContext *)context {
    NSUUID *uuid = [touch touchUUID];
    if (!uuid || ![gSpaceTouches containsObject:uuid]) {
        %orig;
        return;
    }
    [gSpaceTouches removeObject:uuid];

    SCPAction action = SCPActionForKey([self keyHitTest:[touch locationInView:self]]);
    if (action == SCPActionNone) {
        %orig;
        return;
    }

    // Turn the touch-up into a cancel: the keyboard cleans up the touch (highlight, popups)
    // and returns the execution context, but nothing reaches the input manager.
    UIKBTouchState *cancelled = [%c(UIKBTouchState) touchStateForTouchUUID:uuid withTimestamp:touch.timestamp phase:UITouchPhaseCancelled location:[touch locationInView:self] pathIndex:(unsigned char)touch.pathIndex inView:self];
    [self touchCancelled:cancelled ?: touch executionContext:context];

    // Edit the text once the keyboard has finished this task.
    dispatch_async(dispatch_get_main_queue(), ^{
        SCPPerform(action);
    });
}

- (void)touchCancelled:(UIKBTouchState *)touch executionContext:(UIKeyboardTaskExecutionContext *)context {
    NSUUID *uuid = [touch touchUUID];
    if (uuid) [gSpaceTouches removeObject:uuid];
    %orig;
}

%end

%hook UIKBTree

// Don't let QuickPath (slide-to-type) start on the space key, otherwise the slide is eaten.
- (BOOL)allowsStartingContinuousPath {
    return SCPIsSpaceKey(self) ? NO : %orig;
}

%end

#pragma mark - Constructor

static BOOL SCPShouldLoad(void) {
    NSString *path = [NSProcessInfo processInfo].arguments.firstObject;
    if (!path.length) return NO;

    NSString *process = path.lastPathComponent;
    if ([path containsString:@".appex/"]) return NO;
    if ([path.lowercaseString containsString:@"fileprovider"]) return NO;
    NSArray<NSString *> *blacklist = @[ @"AdSheet", @"CoreAuthUI", @"InCallService", @"MessagesNotificationViewService" ];
    if ([blacklist containsObject:process]) return NO;

    BOOL isSpringBoard = [process isEqualToString:@"SpringBoard"];
    BOOL isApp = [path containsString:@"/Application/"] || [path containsString:@"/Applications/"];
    return isSpringBoard || isApp;
}

%ctor {
    @autoreleasepool {
        if (!SCPShouldLoad()) return;

        SCPKeyMap = @{
            @"x": @(SCPActionCut),
            @"c": @(SCPActionCopy),
            @"v": @(SCPActionPaste),
            @"a": @(SCPActionSelectAll),
            @"z": @(SCPActionUndo),
            @"y": @(SCPActionRedo),
            @"q": @(SCPActionLineStart),
            @"p": @(SCPActionLineEnd),
            @"b": @(SCPActionDocumentStart),
            @"e": @(SCPActionDocumentEnd),
            @"s": @(SCPActionSelectWord),
            @"h": @(SCPActionMoveLeft),
            @"j": @(SCPActionMoveDown),
            @"k": @(SCPActionMoveUp),
            @"l": @(SCPActionMoveRight),
            @"d": @(SCPActionTranslate),
            @"n": @(SCPActionPreviousWord),
            @"m": @(SCPActionNextWord),
            @"delete": @(SCPActionDeleteWord),
        };

        gSpaceTouches = [NSMutableSet set];
        %init;
    }
}
