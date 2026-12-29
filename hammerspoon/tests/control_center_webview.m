// 仅在进程内加载本地页面；无窗口、无 Hammerspoon、无真实设置。
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

@interface PanelTest : NSObject <WKScriptMessageHandler, WKNavigationDelegate>
@property (strong) NSMutableArray *messages;
@end

@implementation PanelTest
- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message {
    [self.messages addObject:message.body];
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    NSString *script = [NSString stringWithContentsOfFile:@"tests/control_center.js"
        encoding:NSUTF8StringEncoding error:nil];
    if (!script) { NSLog(@"无法读取面板测试"); exit(1); }
    [view evaluateJavaScript:script completionHandler:^(id value, NSError *error) {
        if (error || ![value isEqual:@(view.frame.size.width)]) {
            NSLog(@"WebView test failed, width %@, %@", value, error.userInfo);
            exit(1);
        }
        NSArray *actions = [self.messages valueForKey:@"action"];
        NSArray *expected = @[@"ready", @"dock", @"exclude", @"restrict", @"refresh",
                              @"clear", @"refresh", @"manual", @"metrics", @"monitor", @"resetMetrics"];
        if (![actions isEqual:expected]) {
            NSLog(@"面板消息序列异常 %@", actions);
            exit(1);
        }
        NSDictionary *clear = self.messages[5];
        if (![clear[@"scope"] isEqual:@"one"] || ![clear[@"source"] isEqual:@"trackpad"] ||
            ![clear[@"field"] isEqual:@"close"] || ![clear[@"confirmed"] boolValue]) exit(1);
        printf("Control center WebKit %.0f px OK\n", view.frame.size.width);
        exit(0);
    }];
}
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        int width = argc > 1 ? atoi(argv[1]) : 850;
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSString *html = [NSString stringWithContentsOfFile:@"lib/control_center.html"
            encoding:NSUTF8StringEncoding error:nil];
        if (!html) return 1;
        PanelTest *bridge = [PanelTest new];
        bridge.messages = [NSMutableArray array];
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        [config.userContentController addScriptMessageHandler:bridge name:@"rectangle"];
        WKWebView *view = [[WKWebView alloc] initWithFrame:NSMakeRect(0,0,width,640) configuration:config];
        view.navigationDelegate = bridge;
        [view loadHTMLString:html baseURL:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            NSLog(@"等待面板超时");
            exit(1);
        });
        [NSApp run];
    }
    return 1;
}
