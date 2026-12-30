#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// メニューバーの表示制限（MenuBarClientCore）が、この macOS で使えるか。
BOOL PTNRestrictionIsAvailable(void);

/// 指定した項目とアプリだけを残し、ほかを macOS に隠させる。
/// 返したオブジェクトを PTNRestrictionEnd に渡すか、このプロセスが終わると元に戻る。
/// completion は任意のスレッドで呼ばれる。始められなければ nil を返し、completion は呼ばない。
id _Nullable PTNRestrictionBegin(NSArray<NSNumber *> *systemItems,
                                 NSArray<NSString *> *bundleIDs,
                                 void (^NS_SWIFT_SENDABLE completion)(NSError *_Nullable error));

void PTNRestrictionEnd(id restriction);

NS_ASSUME_NONNULL_END
