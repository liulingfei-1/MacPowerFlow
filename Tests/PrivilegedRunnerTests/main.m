#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "../../PowerFlow/PrivilegedMetricsRunner.h"
#import "../../Shared/PrivilegedMetricsXPCProtocol.h"

// Exercise the production state machine without touching launchd or authd.
@interface MPFPrivilegedMetricsRunner (Testing)
- (void)connectToInstalledHelper;
- (NSString *)exactRequirementForBundledHelper:(NSError **)error;
- (NSString *)exactRequirementForCodeAtURL:(NSURL *)url expectedIdentifier:(NSString *)identifier
                           checkNestedCode:(BOOL)nested operation:(NSString *)operation error:(NSError **)error;
- (BOOL)codeAtURL:(NSURL *)url matchesExactRequirement:(NSString *)requirement;
- (BOOL)installedConfigurationMatchesCurrentClient;
- (BOOL)runAuthorizedInstaller:(NSError **)error;
- (void)connectionFailedForGeneration:(NSUInteger)generation message:(NSString *)message;
- (void)scheduleConnectionRetryAfter:(NSTimeInterval)delay;
- (void)receivedProtocolVersion:(NSInteger)version generation:(NSUInteger)generation;
- (void)requestSamplingForGeneration:(NSUInteger)generation;
- (id<MPFPrivilegedMetricsClientProtocol>)receiverForGeneration:(NSUInteger)generation;
@end

@interface TestRunner : MPFPrivilegedMetricsRunner
@property BOOL helperMatches;
@property BOOL clientMatches;
@property BOOL preflight;
@property BOOL scheduleRetries;
@property NSUInteger connections;
@property NSUInteger installations;
@end
@implementation TestRunner
- (NSString *)exactRequirementForBundledHelper:(NSError **)error { return @"test"; }
- (BOOL)codeAtURL:(NSURL *)url matchesExactRequirement:(NSString *)requirement { return self.helperMatches; }
- (BOOL)installedConfigurationMatchesCurrentClient { return self.clientMatches; }
- (BOOL)runAuthorizedInstaller:(NSError **)error {
    self.installations++;
    *error = [NSError errorWithDomain:@"Test" code:1 userInfo:nil];
    return NO;
}
- (void)connectToInstalledHelper {
    self.connections++;
    if (self.preflight) { [super connectToInstalledHelper]; }
}
- (void)scheduleConnectionRetryAfter:(NSTimeInterval)delay {
    if (self.scheduleRetries) { [super scheduleConnectionRetryAfter:delay]; }
}
@end

@interface SamplingProxy : NSObject <MPFPrivilegedMetricsServiceProtocol>
@property NSInteger interval;
@property NSUInteger starts;
@property BOOL busy;
@property NSInteger fanPercent;
@property NSUInteger fanWrites;
@property NSInteger version;
@end
@implementation SamplingProxy
- (void)protocolVersionWithReply:(void (^)(NSInteger))reply { reply(self.version ?: 4); }
- (void)setFanBoostPercent:(NSInteger)percent durationSeconds:(NSInteger)seconds reply:(MPFFanReply)reply {
    self.fanWrites++;
    self.fanPercent = percent;
    reply(YES, percent, seconds, nil);
}
- (void)recoverFanAutomaticWithReply:(MPFFanReply)reply { self.fanWrites++; reply(YES, 0, 0, nil); }
- (void)queryFanBoostWithReply:(MPFFanReply)reply { reply(YES, self.fanPercent, self.fanPercent ? 240 : 0, nil); }
- (void)startSamplingWithReply:(void (^)(BOOL, NSString *))reply { self.starts++; reply(NO, @"Legacy selector must not be used"); }
- (void)startSamplingWithInterval:(NSInteger)seconds reply:(void (^)(BOOL, NSString *))reply {
    self.interval = seconds; self.starts++; reply(!self.busy, self.busy ? @"MPF_RETRY_SESSION_BUSY" : nil);
}
- (void)stopSamplingWithReply:(void (^)(BOOL, NSString *))reply { reply(YES, nil); }
- (void)queryLowPowerModeForSource:(NSInteger)source reply:(void (^)(BOOL, BOOL, NSString *))reply { reply(NO, NO, @"Not expected"); }
- (void)setLowPowerModeForSource:(NSInteger)source enabled:(NSInteger)enabled reply:(void (^)(BOOL, BOOL, NSString *))reply { reply(NO, NO, @"Not expected"); }
@end

@interface FanPipe : NSObject
@property (copy) void (^interruptionHandler)(void);
@property (copy) void (^invalidationHandler)(void);
@property (strong) NSXPCInterface *remoteObjectInterface;
@property (strong) SamplingProxy *proxy;
@property BOOL signedConnection;
@property BOOL closed;
@end
@implementation FanPipe
- (void)setCodeSigningRequirement:(NSString *)requirement { self.signedConnection = [requirement isEqual:@"test"]; }
- (void)activate {}
- (void)invalidate { self.closed = YES; }
- (id)remoteObjectProxyWithErrorHandler:(void (^)(NSError *))handler { return self.proxy; }
@end

@interface FanRunner : TestRunner
@property (strong) FanPipe *pipe;
@property NSUInteger opens;
@end
@implementation FanRunner
- (NSXPCConnection *)newFanConnection { self.opens++; return (NSXPCConnection *)self.pipe; }
@end

static void require(BOOL condition, NSString *message) {
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}
static dispatch_queue_t worker(TestRunner *runner) {
    return object_getIvar(runner, class_getInstanceVariable(MPFPrivilegedMetricsRunner.class, "_workerQueue"));
}
static void flush(TestRunner *runner) { dispatch_sync(worker(runner), ^{}); }
static void start(TestRunner *runner, BOOL allow) {
    [runner startAllowingInstallation:allow dataHandler:^(NSData *data) {}
                         stateHandler:^(MPFPrivilegedMetricsRunnerState state, NSString *message) {}];
    flush(runner);
}
static void pauseBriefly(void) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 2) {
            MPFPrivilegedMetricsRunner *client = [MPFPrivilegedMetricsRunner new];
            NSString *bundle = [NSString stringWithUTF8String:argv[1]];
            NSString *lib = [bundle stringByAppendingPathComponent:@"Contents/Library/LaunchServices"];
            for (NSString *suffix in @[@"PrivilegedHelper", @"PrivilegedInstaller"]) {
                NSString *identifier = [@"com.llf.MacPowerFlow." stringByAppendingString:suffix];
                NSURL *url = [NSURL fileURLWithPath:[lib stringByAppendingPathComponent:identifier]];
                NSError *error = nil;
                NSString *expected = [client exactRequirementForCodeAtURL:url expectedIdentifier:identifier
                                                          checkNestedCode:NO operation:suffix error:&error];
                require(expected && !error && [expected componentsSeparatedByString:@"cdhash"].count == 3,
                    error.localizedDescription ?: @"missing per-architecture identities");
                require([client codeAtURL:url matchesExactRequirement:expected], @"universal tool must match both of its slices");
                require(![client codeAtURL:[NSURL fileURLWithPath:bundle] matchesExactRequirement:expected], @"app cannot run as helper");
                NSXPCConnection *pipe = [[NSXPCConnection alloc] initWithMachServiceName:@"local.MPF.Tests" options:0];
                [pipe setCodeSigningRequirement:expected];
                [pipe invalidate];
            }
            puts("PASS: both universal tools pass the production identity check and XPC requirement parser");
        }
        for (NSNumber *allow in @[@NO, @YES]) {
            TestRunner *runner = [TestRunner new]; runner.preflight = YES;
            start(runner, allow.boolValue);
            require(runner.installations == (allow.boolValue ? 1 : 0), @"missing helper respects explicit installation permission");
            require(runner.state == MPFPrivilegedMetricsRunnerStateFailed, @"unavailable helper exits startup cleanly");
        }
        puts("PASS: missing helper never prompts automatically; explicit action can install");
        for (NSNumber *allow in @[@NO, @YES]) {
            TestRunner *runner = [TestRunner new]; runner.preflight = YES; runner.helperMatches = YES;
            start(runner, allow.boolValue);
            require(runner.installations == (allow.boolValue ? 1 : 0), @"outdated client identity respects explicit installation permission");
        }
        puts("PASS: changed client identity is recognized even when helper binary matches");
        TestRunner *slow = [TestRunner new]; slow.helperMatches = YES; slow.clientMatches = YES;
        start(slow, YES);
        dispatch_sync(worker(slow), ^{
            for (int i = 0; i < 16; i++) {
                NSUInteger generation = [[slow valueForKey:@"connectionGeneration"] unsignedIntegerValue];
                [slow connectionFailedForGeneration:generation message:@"cold boot timeout"];
            }
        });
        require(slow.installations == 0, @"matching helper timeouts never trigger reinstall");
        require(slow.state == MPFPrivilegedMetricsRunnerStateFailed, @"cold boot retries are bounded");
        puts("PASS: 16 matching-helper timeouts end without reinstall or a password prompt");
        TestRunner *stopped = [TestRunner new]; stopped.scheduleRetries = YES;
        start(stopped, NO);
        dispatch_sync(worker(stopped), ^{ [stopped scheduleConnectionRetryAfter:0.04]; });
        [stopped stop]; flush(stopped); pauseBriefly(); flush(stopped);
        require(stopped.connections == 1, @"stopped session ignores pending reconnect");
        require(stopped.state == MPFPrivilegedMetricsRunnerStateIdle, @"stop stays idle");
        puts("PASS: delayed retry cannot reconnect after stop");
        TestRunner *restarted = [TestRunner new]; restarted.scheduleRetries = YES;
        start(restarted, NO);
        dispatch_sync(worker(restarted), ^{ [restarted scheduleConnectionRetryAfter:0.04]; });
        [restarted stop]; flush(restarted); start(restarted, NO);
        pauseBriefly(); flush(restarted);
        require(restarted.connections == 2, @"old retry cannot enter the new session");
        [restarted stop]; flush(restarted);
        puts("PASS: stop/start ignores previous session retry");
        for (NSNumber *interval in @[@2, @5, @10]) {
            TestRunner *runner = [TestRunner new];
            require([runner configureSamplingInterval:interval.integerValue], @"allowed cadence accepted");
            require(![runner configureSamplingInterval:3], @"arbitrary cadence rejected");
            start(runner, NO);
            require(![runner configureSamplingInterval:2], @"active runner cannot mutate cadence in place");
            SamplingProxy *proxy = [SamplingProxy new];
            [runner setValue:proxy forKey:@"serviceProxy"];
            dispatch_sync(worker(runner), ^{ [runner receivedProtocolVersion:4 generation:0]; });
            flush(runner);
            require(proxy.starts == 1 && proxy.interval == interval.integerValue, @"selected cadence actually crosses v4 XPC");
            [runner stop]; flush(runner);
        }
        puts("PASS: fixed 2/5/10 second intervals cross XPC; invalid and in-place interval changes rejected");
        TestRunner *oldProtocol = [TestRunner new];
        start(oldProtocol, NO);
        SamplingProxy *oldProxy = [SamplingProxy new];
        [oldProtocol setValue:oldProxy forKey:@"serviceProxy"];
        dispatch_sync(worker(oldProtocol), ^{ [oldProtocol receivedProtocolVersion:2 generation:0]; });
        require(oldProtocol.state == MPFPrivilegedMetricsRunnerStateFailed && oldProxy.starts == 0,
                @"v2 helper rejected before sending unknown v4 selector");
        require(oldProtocol.needsUpdate && oldProtocol.installations == 0, @"protocol mismatch never authorizes implicitly");
        puts("PASS: v2 helper fails safely before new selector and never auto-installs");
        TestRunner *busy = [TestRunner new];
        start(busy, NO);
        SamplingProxy *busyProxy = [SamplingProxy new]; busyProxy.busy = YES;
        [busy setValue:busyProxy forKey:@"serviceProxy"];
        dispatch_sync(worker(busy), ^{ [busy receivedProtocolVersion:4 generation:0]; });
        flush(busy); [busy stop]; flush(busy);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        flush(busy);
        require(busyProxy.starts == 1 && busy.state == MPFPrivilegedMetricsRunnerStateIdle,
                @"pending cadence-start handoff retry cannot undo stop");
        puts("PASS: busy-session start retry stays cancelled after stop");
        TestRunner *invalidPower = [TestRunner new];
        __block BOOL rejected = NO;
        [invalidPower setLowPowerModeForSource:99 enabled:YES completion:^(BOOL success, BOOL actual, NSString *message) {
            rejected = !success && message.length > 0;
        }];
        pauseBriefly();
        require(rejected && invalidPower.connections == 0 && invalidPower.installations == 0,
                @"invalid power source rejected before connection/auth");
        puts("PASS: invalid low-power source never connects or authorizes");
        FanRunner *fan = [FanRunner new];
        fan.helperMatches = YES;
        fan.clientMatches = YES;
        fan.pipe = [FanPipe new];
        fan.pipe.proxy = [SamplingProxy new];
        __block NSInteger fanResult = -2;
        __block NSUInteger fanReplies = 0;
        MPFFanReply fanReply = ^(BOOL success, NSInteger actual, NSInteger remaining, NSString *message) {
            fanReplies++;
            fanResult = success ? actual : -1;
        };
        [fan setFanBoostPercent:50 durationSeconds:300 completion:fanReply];
        pauseBriefly();
        require(fanResult == -1 && fan.opens == 0, @"unapproved preset must never open a connection");
        [fan setFanBoostPercent:85 durationSeconds:300 completion:fanReply];
        pauseBriefly();
        require(fanResult == 85 && fan.pipe.signedConnection && !fan.pipe.closed, @"authenticated fan lease");
        [fan queryFanBoostWithCompletion:fanReply];
        pauseBriefly();
        require(fan.opens == 1 && fanResult == 85 && !fan.pipe.closed, @"query must retain the lease");
        [fan setFanBoostPercent:0 durationSeconds:0 completion:fanReply];
        pauseBriefly();
        require(fanResult == 0 && fan.pipe.closed && fanReplies == 4, @"release completes once and closes");
        for (NSNumber *duration in @[@20, @(-1)]) {
            [fan setFanBoostPercent:70 durationSeconds:duration.integerValue completion:fanReply];
            pauseBriefly();
            require(fanResult == 70, @"short trial and continuous modes cross XPC");
            [fan setFanBoostPercent:0 durationSeconds:0 completion:fanReply];
            pauseBriefly();
        }
        [fan recoverFanAutomaticWithCompletion:fanReply];
        pauseBriefly();
        require(fanResult == 0 && fan.pipe.proxy.fanWrites == 7, @"explicit recovery");
        fan.pipe.proxy.version = 3;
        [fan setFanBoostPercent:70 durationSeconds:300 completion:fanReply];
        pauseBriefly();
        require(fanResult == -1 && fan.pipe.proxy.fanWrites == 7 && fan.installations == 0, @"no v4 writes on old helper");
        puts("PASS: independent validated fan lease, stop, protocol mismatch and no implicit authorization");
        TestRunner *callbacks = [TestRunner new];
        __block NSUInteger received = 0;
        [callbacks startAllowingInstallation:NO dataHandler:^(NSData *data) { received++; }
                               stateHandler:^(MPFPrivilegedMetricsRunnerState state, NSString *message) {}];
        flush(callbacks);
        id<MPFPrivilegedMetricsClientProtocol> oldReceiver = [callbacks receiverForGeneration:0];
        [callbacks stop]; flush(callbacks);
        [callbacks startAllowingInstallation:NO dataHandler:^(NSData *data) { received++; }
                               stateHandler:^(MPFPrivilegedMetricsRunnerState state, NSString *message) {}];
        flush(callbacks);
        [oldReceiver receiveData:[NSData dataWithBytes:"old" length:3]];
        [oldReceiver serviceDidFail:@"old connection failure"];
        flush(callbacks); pauseBriefly();
        require(received == 0 && callbacks.isRunning, @"old connection cannot deliver to or stop new stream");
        NSUInteger generation = [[callbacks valueForKey:@"connectionGeneration"] unsignedIntegerValue];
        id<MPFPrivilegedMetricsClientProtocol> receiver = [callbacks receiverForGeneration:generation];
        [receiver receiveData:[NSData dataWithBytes:"new" length:3]];
        flush(callbacks); pauseBriefly();
        require(received == 1, @"current connection continues delivering data");
        [receiver serviceDidFail:@"current failure"]; flush(callbacks);
        require(callbacks.state == MPFPrivilegedMetricsRunnerStateFailed, @"current connection failure remains actionable");
        puts("PASS: connection-bound receiver rejects stale data/failure across cadence restart");
        return 0;
    }
}
