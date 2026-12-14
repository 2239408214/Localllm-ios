#import "LlamaBridge.h"
#import "llama.h"
#include <cstring>
#include <cstdarg>
#include <vector>
#include <string>

@interface LlamaBridge () {
    struct llama_model * _model;
    struct llama_context * _ctx;
    const struct llama_vocab * _vocab;
    NSString * _lastDiagnostics;
}
@end

@implementation LlamaBridge

- (instancetype)init {
    if (self = [super init]) {
        _model = nullptr; _ctx = nullptr; _vocab = nullptr;
        _lastDiagnostics = @"";
        llama_backend_init();
    }
    return self;
}
- (void)dealloc { [self unload]; }
- (BOOL)isLoaded { return _model != nullptr && _ctx != nullptr; }
- (NSString *)lastDiagnostics { return _lastDiagnostics ?: @""; }

static void L(NSMutableString *s, NSString *fmt, ...) {
    va_list a; va_start(a, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:a]; va_end(a);
    [s appendFormat:@"%@\n", line];
    NSLog(@"[v2] %@", line);
}
static NSError *Err(NSString *msg) {
    return [NSError errorWithDomain:@"LlamaBridge" code:1 userInfo:@{NSLocalizedDescriptionKey: msg}];
}

// 用 Qwen 模板拼 prompt（Swift 侧调用；桥接内部不自动读模板）
+ (NSString *)qwenPromptForUser:(NSString *)user {
    return [NSString stringWithFormat:
        @"<|im_start|>system\nYou are a helpful assistant.<|im_end|>\n<|im_start|>user\n%@<|im_end|>\n<|im_start|>assistant\n", user];
}

- (BOOL)loadModelAtPath:(NSString *)path contextLength:(int32_t)ctx {
    [self unload];
    NSMutableString *d = [NSMutableString string];
    L(d, @"load path=%@", path);
    struct llama_model_params mp = llama_model_default_params();
    mp.n_gpu_layers = 0; // 纯 CPU（与最小测试一致）
    _model = llama_model_load_from_file([path fileSystemRepresentation], mp);
    if (!_model) { _lastDiagnostics=d; return NO; }
    _vocab = llama_model_get_vocab(_model);

    struct llama_context_params cp = llama_context_default_params();
    cp.n_ctx = (uint32_t)ctx;
    cp.n_batch = 1024;
    cp.n_threads = 4;
    cp.n_threads_batch = 4;
    _ctx = llama_init_from_model(_model, cp);
    if (!_ctx) { llama_model_free(_model); _model=nullptr; _vocab=nullptr;
        _lastDiagnostics=d; return NO; }
    L(d, @"loaded ok n_ctx=%u n_batch=%u n_vocab=%d",
      llama_n_ctx(_ctx), llama_n_ubatch(_ctx), llama_vocab_n_tokens(_vocab));
    _lastDiagnostics = d;
    return YES;
}

- (void)unload {
    if (_ctx) { llama_free(_ctx); _ctx = nullptr; }
    if (_model) { llama_model_free(_model); _model = nullptr; }
    _vocab = nullptr;
}

- (int)tokenCountForText:(NSString *)text {
    if (!_vocab) return -1;   // 未加载模型，Swift 侧回退估算
    std::string s([text UTF8String]);
    int32_t n = llama_tokenize(_vocab, s.data(), (int32_t)s.size(), nullptr, 0, true, true);
    if (n < 0) n = -n;
    return (int)n;
}

- (nullable NSString *)generateWithPrompt:(NSString *)prompt
                               maxTokens:(int32_t)maxTokens
                             temperature:(float)temperature
                                    topP:(float)topP
                                onToken:(void (^)(NSString *))onToken
                             cancelCheck:(BOOL (^)(void))cancelCheck
                                   error:(NSError **)error {
    if (![self isLoaded]) { if(error)*error=Err(@"模型未加载"); return nil; }
    NSMutableString *d = [NSMutableString string];
    L(d, @"generate maxTokens=%d temp=%.3f topP=%.3f", maxTokens, temperature, topP);

    // 每次生成前清空 KV cache（与最小测试一致：fresh 状态）
    llama_kv_cache_clear(_ctx);

    // tokenize（负数取绝对值）
    std::string p([prompt UTF8String]);
    int32_t n = llama_tokenize(_vocab, p.data(), (int32_t)p.size(), nullptr, 0, true, true);
    if (n<0) n=-n;
    if (n<=0) { _lastDiagnostics=d; if(error)*error=Err(@"tokenize 返回 0"); return nil; }
    std::vector<llama_token> toks(n);
    int32_t rn = llama_tokenize(_vocab, p.data(), (int32_t)p.size(), toks.data(), n, true, true);
    if (rn<0) rn=-rn; if (rn>0 && rn<=n) toks.resize(rn);
    n = (int32_t)toks.size();
    if (n >= (int32_t)llama_n_ctx(_ctx)) { _lastDiagnostics=d; if(error)*error=Err(@"上下文溢出"); return nil; }
    L(d, @"prompt tokens=%d", n);

    // 采样链（与最小测试同款官方 API）：temp=0 用 greedy；>0 用 top_p+temp+dist
    struct llama_sampler_chain_params sp = llama_sampler_chain_default_params();
    struct llama_sampler *smpl = llama_sampler_chain_init(sp);
    if (temperature <= 0.01f) {
        llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
        L(d, @"sampler=greedy");
    } else {
        if (topP < 1.0f) llama_sampler_chain_add(smpl, llama_sampler_init_top_p(topP, 1));
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(1234));
        L(d, @"sampler=top_p+temp+dist");
    }

    // prompt decode（官方 batch helper）
    struct llama_batch b1 = llama_batch_get_one(toks.data(), n);
    int32_t d1 = llama_decode(_ctx, b1);
    L(d, @"decode(prompt)=%d", d1);
    if (d1<0) { llama_sampler_free(smpl); _lastDiagnostics=d; if(error)*error=Err(@"prompt decode 失败"); return nil; }

    std::vector<llama_token> gen;
    NSString *stop = @"max_tokens";
    for (int i=0;i<maxTokens;i++) {
        if (cancelCheck && cancelCheck()) { stop=@"cancelled"; break; }
        llama_token id = llama_sampler_sample(smpl, _ctx, -1);
        if (llama_vocab_is_eog(_vocab, id)) { stop=@"eos"; break; }
        gen.push_back(id);

        char pb[256]={0};
        int32_t pn = llama_token_to_piece(_vocab, id, pb, sizeof(pb), 0, true);
        if (pn>0) {
            NSString *t = [[NSString alloc] initWithBytes:pb length:pn encoding:NSUTF8StringEncoding];
            if (t && onToken) onToken(t);
        }

        llama_token one = id;
        struct llama_batch b2 = llama_batch_get_one(&one, 1);
        int32_t d2 = llama_decode(_ctx, b2);
        if (d2<0) { stop=@"decode_failed"; break; }
        if (n + i + 1 >= (int32_t)llama_n_ctx(_ctx)) { stop=@"context_full"; break; }
    }
    L(d, @"stop=%@ tokens=%d", stop, (int)gen.size());

    llama_sampler_free(smpl);
    if (gen.empty()) { _lastDiagnostics=d; if(error)*error=Err([NSString stringWithFormat:@"生成 0 token（%@）", stop]); return nil; }

    std::vector<char> ob(gen.size()*8+256,0);
    int32_t dn = llama_detokenize(_vocab, gen.data(), (int32_t)gen.size(), ob.data(), (int32_t)ob.size(), true, true);
    NSString *text = dn>0 ? [[NSString alloc] initWithBytes:ob.data() length:dn encoding:NSUTF8StringEncoding] : @"";
    _lastDiagnostics = d;
    return text;
}

// 最小测试入口（保留原样，供诊断）
- (NSString *)runMinimalTestWithModelPath:(NSString *)path {
    NSMutableString *log = [NSMutableString string];
    L(log, @"=== v2 MINIMAL TEST ===");
    L(log, @"HEADER SESSION=%d STATE=%d (expect 9/2)", LLAMA_SESSION_VERSION, LLAMA_STATE_SEQ_VERSION);
    if (![self loadModelAtPath:path contextLength:1024]) { [log appendString:@"load failed\n"]; return log; }
    NSString *prompt = [LlamaBridge qwenPromptForUser:@"你好，请只用一句话介绍自己。"];
    NSString *out = [self generateWithPrompt:prompt maxTokens:64 temperature:0 topP:1
        onToken:^(NSString *t){} cancelCheck:^BOOL{return NO;} error:nil];
    [log appendFormat:@"OUTPUT=%@\n", out ?: @"(nil)"];
    [log appendFormat:@"DIAG:\n%@", self.lastDiagnostics];
    [self unload];
    return log;
}

@end
