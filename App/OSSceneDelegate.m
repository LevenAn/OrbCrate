#import "OSSceneDelegate.h"
#import "OSWorkspaceViewController.h"

@implementation OSSceneDelegate {
    OSWorkspaceViewController *_workspace;
}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
     options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:UIWindowScene.class]) return;

    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    _workspace = [OSWorkspaceViewController new];
    self.window.rootViewController = [[UINavigationController alloc] initWithRootViewController:_workspace];
    [self.window makeKeyAndVisible];
    [self scene:scene openURLContexts:connectionOptions.URLContexts];
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
    for (UIOpenURLContext *entry in URLContexts) {
        if (entry.URL.isFileURL && [entry.URL.pathExtension.lowercaseString isEqualToString:@"orb"]) {
            [_workspace openOrbPackageAtURL:entry.URL];
        }
    }
}
@end
