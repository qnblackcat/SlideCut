#pragma once

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#pragma mark - Private interfaces

@interface UIKBTree : NSObject
- (NSString *)name;
- (NSString *)unhashedName;
- (NSString *)representedString;
- (NSString *)displayString;
- (NSString *)variantDisplayString;
- (NSDictionary *)properties;
@end

@interface UIKBTouchState : NSObject
+ (instancetype)touchStateForTouchUUID:(NSUUID *)uuid withTimestamp:(NSTimeInterval)timestamp phase:(UITouchPhase)phase location:(CGPoint)location pathIndex:(unsigned char)pathIndex inView:(UIView *)view;
- (NSUUID *)touchUUID;
- (NSUInteger)tapCount;
- (NSTimeInterval)timestamp;
- (NSUInteger)pathIndex;
- (CGPoint)locationInView:(UIView *)view;
@end

@interface UIKeyboardTaskExecutionContext : NSObject
@end

@interface UIKeyboardLayoutStar : UIView
- (UIKBTree *)keyHitTest:(CGPoint)point;
- (void)touchCancelled:(UIKBTouchState *)touch executionContext:(UIKeyboardTaskExecutionContext *)context;
@end

@interface UIKBInputDelegateManager : NSObject
- (void)insertText:(NSString *)text;
@end

@interface UIKeyboardImpl : UIView
+ (instancetype)sharedInstance;
+ (instancetype)activeInstance;
- (id)delegateAsResponder;
- (id)inputDelegate;
- (UIKBInputDelegateManager *)inputDelegateManager;
- (void)deleteBackward;
- (void)insertText:(NSString *)text;
@end

@interface UIFieldEditor : UIView
+ (instancetype)sharedFieldEditor;
- (void)revealSelection;
@end

@interface UIResponder (SlideCutPlusPrivate)
- (void)executeEditCommandWithCallback:(NSString *)command;  // WKContentView
- (NSString *)selectedText;                                   // WKContentView
- (void)selectWordBackward;
- (void)scrollSelectionToVisible:(BOOL)animated;
- (void)_define:(id)term;
- (void)_translate:(id)sender;
- (void)_moveLeft:(BOOL)extending withHistory:(id)history;
- (void)_moveRight:(BOOL)extending withHistory:(id)history;
- (void)_moveUp:(BOOL)extending withHistory:(id)history;
- (void)_moveDown:(BOOL)extending withHistory:(id)history;
- (void)_moveToStartOfLine:(BOOL)extending withHistory:(id)history;
- (void)_moveToEndOfLine:(BOOL)extending withHistory:(id)history;
- (void)_moveToStartOfWord:(BOOL)extending withHistory:(id)history;
- (void)_moveToEndOfWord:(BOOL)extending withHistory:(id)history;
- (void)_moveToStartOfDocument:(BOOL)extending withHistory:(id)history;
- (void)_moveToEndOfDocument:(BOOL)extending withHistory:(id)history;
@end

#pragma mark - Actions

typedef NS_ENUM(NSInteger, SCPAction) {
    SCPActionNone = 0,
    SCPActionCut,
    SCPActionCopy,
    SCPActionPaste,
    SCPActionSelectAll,
    SCPActionUndo,
    SCPActionRedo,
    SCPActionLineStart,
    SCPActionLineEnd,
    SCPActionDocumentStart,
    SCPActionDocumentEnd,
    SCPActionSelectWord,
    SCPActionMoveLeft,
    SCPActionMoveDown,
    SCPActionMoveUp,
    SCPActionMoveRight,
    SCPActionTranslate,
    SCPActionPreviousWord,
    SCPActionNextWord,
    SCPActionDeleteWord,
};
