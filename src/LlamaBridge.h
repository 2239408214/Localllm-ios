#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN

/// v2 全新推理桥接：基于 llama.cpp b4999（commit 7242dd96）经典稳定 API。
/// 严格照官方 llama-cli 逻辑：default_params + greedy 采样链 + llama_batch_get_one。
/// 一次性离线最小测试，无 UI / 无流式 / 不读模板。
@interface LlamaBridge : NSObject
- (NSString *)runMinimalTestWithModelPath:(NSString *)path;
@property (nonatomic, strong, readonly) NSString *lastOutput;
@end
NS_ASSUME_NONNULL_END
