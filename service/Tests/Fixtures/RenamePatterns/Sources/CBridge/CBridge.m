#import "CBridge.h"

int bridge_add(int left, int right) { return left + right; }
int bridge_named(int value) { return value; }

@implementation BridgeObject
- (void)loadItem:(int)item { self.amount = item; [self.delegate bridgeDidLoad:item]; }
- (int)sumOf:(int)left with:(int)right { return bridge_add(left, right); }
+ (instancetype)sharedBridge { return [BridgeObject new]; }
@end
