#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

int bridge_add(int left, int right);
int bridge_named(int value) __attribute__((swift_name("bridgeNamed(_:)")));

typedef NS_ENUM(NSInteger, BridgeShade) { BridgeShadeLight, BridgeShadeDark };

@protocol BridgeDelegate <NSObject>
- (void)bridgeDidLoad:(int)item;
@optional
- (void)bridgeMayFail;
@end

@interface BridgeObject : NSObject
@property(nonatomic) int amount;
@property(nonatomic, weak, nullable) id<BridgeDelegate> delegate;
- (void)loadItem:(int)item;
- (int)sumOf:(int)left with:(int)right;
+ (instancetype)sharedBridge;
@end

NS_ASSUME_NONNULL_END
