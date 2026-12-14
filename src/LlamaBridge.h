#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN

/// v2 推理桥接：基于 llama.cpp b4999（commit 7242dd96）经典稳定 API。
/// 内核与已跑通的最小测试完全一致：default_params + 官方采样链 + llama_batch_get_one。
@interface LlamaBridge : NSObject

@property (nonatomic, strong, readonly) NSString *lastDiagnostics;
@property (nonatomic, readonly) BOOL isLoaded;

/// 加载模型（纯 CPU），ctx 指定上下文长度。成功返回 YES。
- (BOOL)loadModelAtPath:(NSString *)path contextLength:(int32_t)ctx;

/// 卸载并释放模型/上下文。
- (void)unload;

/// 用当前 tokenizer 统计文本 token 数（纯计数，不 decode / 不采样）。
/// 模型未加载时返回 -1（Swift 侧回退估算）。
- (int)tokenCountForText:(NSString *)text;

/// 生成：prompt 由 Swift 侧用 Qwen 模板拼好（桥接不读模板，与最小测试一致）。
/// 每次调用清空 KV cache，逐 token 通过 onToken 回调（后台线程），cancelCheck 返回 YES 时中止。
/// 返回完整文本；错误通过 NSError** 传出。
- (nullable NSString *)generateWithPrompt:(NSString *)prompt
                               maxTokens:(int32_t)maxTokens
                             temperature:(float)temperature
                                    topP:(float)topP
                                onToken:(void (^_Nonnull)(NSString * _Nonnull))onToken
                             cancelCheck:(BOOL (^_Nonnull)(void))cancelCheck
                                   error:(NSError **)error;

/// 最小测试入口（保留，供诊断）。
- (NSString *)runMinimalTestWithModelPath:(NSString *)path;

@end
NS_ASSUME_NONNULL_END
