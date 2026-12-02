#import "include/cleverpush_flutter/CleverPushPlugin.h"
#import "include/cleverpush_flutter/CPChatViewFlutter.h"
#import "include/cleverpush_flutter/CPStoryViewFlutter.h"
#import "include/cleverpush_flutter/UIColor+HexString.h"
#import <objc/runtime.h>
#import <UserNotifications/UserNotifications.h>

@interface CleverPushPlugin ()

@property (strong, nonatomic) CPNotificationOpenedResult *coldStartOpenResult;
@property (strong, nonatomic) NSDictionary *appLaunchOptions;
@property (strong, nonatomic) NSMutableArray *pendingNotificationEvents;
@property (nonatomic) BOOL hasNotificationOpenedHandler;
@property (nonatomic) BOOL dartInitialized;
@property (nonatomic) BOOL engineAttached;
@property (strong, nonatomic) NSHashTable<id<FlutterPluginRegistrar>> *attachedRegistrars;

@end

@implementation CleverPushPlugin

+ (instancetype)sharedInstance {
    static CleverPushPlugin *sharedInstance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedInstance = [CleverPushPlugin new];
    });
    return sharedInstance;
}

+ (void)registerWithRegistrar:(NSObject <FlutterPluginRegistrar> *)registrar {
    CleverPushPlugin *plugin = CleverPushPlugin.sharedInstance;
    plugin.hasNotificationOpenedHandler = NO;
    plugin.registrar = registrar;

    if (!plugin.attachedRegistrars) {
        plugin.attachedRegistrars = [NSHashTable weakObjectsHashTable];
    }
    [plugin.attachedRegistrars addObject:registrar];

    plugin.channel = [FlutterMethodChannel
                      methodChannelWithName:@"CleverPush"
                      binaryMessenger:[registrar messenger]];
    plugin.engineAttached = YES;

    [registrar addMethodCallDelegate:plugin channel:plugin.channel];

    CPChatViewFlutterFactory *factory = [[CPChatViewFlutterFactory alloc] initWithMessenger:registrar.messenger];
    [registrar registerViewFactory:factory withId:@"cleverpush-chat-view"];

    CPStoryViewFlutterFactory *storyFactory = [[CPStoryViewFlutterFactory alloc] initWithMessenger:registrar.messenger];
    [registrar registerViewFactory:storyFactory withId:@"cleverpush-story-view"];

    [registrar addApplicationDelegate:CleverPushPlugin.sharedInstance];
    
    NSString *storedChannelId = [[NSUserDefaults standardUserDefaults]
                                 stringForKey:@"CleverPush_CHANNEL_ID"];
    if (storedChannelId && storedChannelId.length > 0) {
        __weak CleverPushPlugin *weakSelf = CleverPushPlugin.sharedInstance;
        [CleverPush initWithLaunchOptions:nil channelId:storedChannelId
               handleNotificationReceived:^(CPNotificationReceivedResult *result) {
            [weakSelf handleNotificationReceived:result];
        }      handleNotificationOpened:^(CPNotificationOpenedResult *result) {
            if (!weakSelf.hasNotificationOpenedHandler) {
                weakSelf.coldStartOpenResult = result;
            }
        } handleSubscribed:nil autoRegister:NO handleInitialized:nil];
    }

    if ([registrar respondsToSelector:@selector(addSceneDelegate:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
        [registrar performSelector:@selector(addSceneDelegate:)
                        withObject:CleverPushPlugin.sharedInstance];
#pragma clang diagnostic pop
    }
}

- (void)detachFromEngineForRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
    [self.attachedRegistrars removeObject:registrar];
    if (self.attachedRegistrars.count > 0) {
        if (self.registrar == registrar) {
            self.registrar = nil;
        }
        return;
    }

    [CleverPush setLogListener:nil];
    self.engineAttached = NO;
    self.dartInitialized = NO;
    self.channel = nil;
    self.registrar = nil;
}

- (BOOL)isEngineAttached {
    return self.engineAttached && self.channel != nil;
}

- (void)invokeMethodOnChannel:(NSString *)method arguments:(id)arguments {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.engineAttached || !self.channel) {
            return;
        }
        @try {
            [self.channel invokeMethod:method arguments:arguments];
        } @catch (NSException *exception) {
            NSLog(@"CleverPush Flutter: skipped %@ (%@)", method, exception.reason);
        }
    });
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    CleverPushPlugin.sharedInstance.appLaunchOptions = launchOptions;
    NSDictionary *remoteNotif = launchOptions[UIApplicationLaunchOptionsRemoteNotificationKey];
    if (remoteNotif && [CleverPush channelId]) {
        [CleverPush handleSilentNotificationReceived:application UserInfo:remoteNotif completionHandler:nil];
    }
    return YES;
}

- (BOOL)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)connectionOptions API_AVAILABLE(ios(13.0)) {
    NSDictionary *launchOptions = [self connectionOptionsToLaunchOptions:connectionOptions];
    if (launchOptions) {
        CleverPushPlugin.sharedInstance.appLaunchOptions = launchOptions;
    }
    return YES;
}

- (NSDictionary *)connectionOptionsToLaunchOptions:(UISceneConnectionOptions *)connectionOptions API_AVAILABLE(ios(13.0)) {
    NSMutableDictionary *launchOptions = [NSMutableDictionary dictionary];

    if (connectionOptions.notificationResponse) {
        NSDictionary *userInfo = connectionOptions.notificationResponse.notification.request.content.userInfo;
        if (userInfo) {
            launchOptions[UIApplicationLaunchOptionsRemoteNotificationKey] = userInfo;
        }
    }

    for (UIOpenURLContext *urlContext in connectionOptions.URLContexts) {
        if (urlContext.URL) {
            launchOptions[UIApplicationLaunchOptionsURLKey] = urlContext.URL;
            if (urlContext.options.sourceApplication) {
                launchOptions[UIApplicationLaunchOptionsSourceApplicationKey] =
                    urlContext.options.sourceApplication;
            }
        }
        break;
    }

    if (connectionOptions.shortcutItem) {
        launchOptions[UIApplicationLaunchOptionsShortcutItemKey] = connectionOptions.shortcutItem;
    }

    NSUserActivity *userActivity = connectionOptions.userActivities.anyObject;
    if (userActivity) {
        launchOptions[UIApplicationLaunchOptionsUserActivityDictionaryKey] = @{
            UIApplicationLaunchOptionsUserActivityTypeKey: userActivity.activityType,
            @"UIApplicationLaunchOptionsUserActivityKey": userActivity
        };
    }

    return launchOptions.count > 0 ? [NSDictionary dictionaryWithDictionary:launchOptions] : nil;
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
    NSLog(@"CleverPush Flutter: handleMethodCall %@", call.method);
    if ([@"CleverPush#init" isEqualToString:call.method])
        [self initCleverPush:call withResult:result];
    else if ([@"CleverPush#subscribe" isEqualToString:call.method])
        [self subscribe:call withResult:result];
    else if ([@"CleverPush#unsubscribe" isEqualToString:call.method])
        [self unsubscribe:call withResult:result];
    else if ([@"CleverPush#isSubscribed" isEqualToString:call.method])
        [self isSubscribed:call withResult:result];
    else if ([@"CleverPush#areNotificationsEnabled" isEqualToString:call.method])
        [self areNotificationsEnabled:call withResult:result];
    else if ([@"CleverPush#getSubscriptionId" isEqualToString:call.method])
        [self getSubscriptionId:call withResult:result];
    else if ([@"CleverPush#getDeviceToken" isEqualToString:call.method])
        [self getDeviceToken:call withResult:result];
    else if ([@"CleverPush#showTopicsDialog" isEqualToString:call.method])
        [self showTopicsDialog:call withResult:result];
    else if ([@"CleverPush#getNotifications" isEqualToString:call.method])
        [self getNotifications:call withResult:result];
    else if ([@"CleverPush#getNotificationsWithApi" isEqualToString:call.method])
        [self getNotificationsWithApi:call withResult:result];
    else if ([@"CleverPush#getSubscriptionTopics" isEqualToString:call.method])
        [self getSubscriptionTopics:call withResult:result];
    else if ([@"CleverPush#setSubscriptionTopics" isEqualToString:call.method])
        [self setSubscriptionTopics:call withResult:result];
    else if ([@"CleverPush#getAvailableTopics" isEqualToString:call.method])
        [self getAvailableTopics:call withResult:result];
    else if ([@"CleverPush#getAvailableAttributes" isEqualToString:call.method])
        [self getAvailableAttributes:call withResult:result];
    else if ([@"CleverPush#getSubscriptionTags" isEqualToString:call.method])
        [self getSubscriptionTags:call withResult:result];
    else if ([@"CleverPush#addSubscriptionTag" isEqualToString:call.method])
        [self addSubscriptionTag:call withResult:result];
    else if ([@"CleverPush#addSubscriptionTags" isEqualToString:call.method])
        [self addSubscriptionTags:call withResult:result];
    else if ([@"CleverPush#removeSubscriptionTag" isEqualToString:call.method])
        [self removeSubscriptionTag:call withResult:result];
    else if ([@"CleverPush#removeSubscriptionTags" isEqualToString:call.method])
        [self removeSubscriptionTags:call withResult:result];
    else if ([@"CleverPush#getAvailableTags" isEqualToString:call.method])
        [self getAvailableTags:call withResult:result];
    else if ([@"CleverPush#getSubscriptionAttributes" isEqualToString:call.method])
        [self getSubscriptionAttributes:call withResult:result];
    else if ([@"CleverPush#getSubscriptionAttribute" isEqualToString:call.method])
        [self getSubscriptionAttribute:call withResult:result];
    else if ([@"CleverPush#setSubscriptionAttribute" isEqualToString:call.method])
        [self setSubscriptionAttribute:call withResult:result];
    else if ([@"CleverPush#removeSubscriptionAttribute" isEqualToString:call.method])
        [self removeSubscriptionAttribute:call withResult:result];
    else if ([@"CleverPush#removeSubscriptionAttributes" isEqualToString:call.method])
        [self removeSubscriptionAttributes:call withResult:result];
    else if ([@"CleverPush#initNotificationOpenedHandlerParams" isEqualToString:call.method])
        [self initNotificationOpenedHandlerParams];
    else if ([@"CleverPush#setShowNotificationsInForeground" isEqualToString:call.method])
        [self setShowNotificationsInForeground:call withResult:result];
    else if ([@"CleverPush#setProvisionalNotificationAuthorizationEnabled" isEqualToString:call.method])
        [self setProvisionalNotificationAuthorizationEnabled:call withResult:result];
    else if ([@"CleverPush#setTrackingConsentRequired" isEqualToString:call.method])
        [self setTrackingConsentRequired:call withResult:result];
    else if ([@"CleverPush#setTrackingConsent" isEqualToString:call.method])
        [self setTrackingConsent:call withResult:result];
    else if ([@"CleverPush#setIgnoreDisabledNotificationPermission" isEqualToString:call.method])
        [self setIgnoreDisabledNotificationPermission:call withResult:result];
    else if ([@"CleverPush#setAutoRequestNotificationPermission" isEqualToString:call.method])
        [self setAutoRequestNotificationPermission:call withResult:result];
    else if ([@"CleverPush#setBrandingColor" isEqualToString:call.method])
        [self setBrandingColor:call withResult:result];
    else if ([@"CleverPush#enableAppBanners" isEqualToString:call.method])
        [self enableAppBanners:call withResult:result];
    else if ([@"CleverPush#disableAppBanners" isEqualToString:call.method])
        [self disableAppBanners:call withResult:result];
    else if ([@"CleverPush#enableDevelopmentMode" isEqualToString:call.method])
        [self enableDevelopmentMode:call withResult:result];
    else if ([@"CleverPush#setLogListener" isEqualToString:call.method])
        [self setLogListener:call withResult:result];
    else if ([@"CleverPush#trackPageView" isEqualToString:call.method])
        [self trackPageView:call withResult:result];
    else if ([@"CleverPush#setAuthorizerToken" isEqualToString:call.method])
        [self setAuthorizerToken:call withResult:result];
    else if ([@"CleverPush#trackEvent" isEqualToString:call.method])
        [self trackEvent:call withResult:result];
    else if ([@"CleverPush#triggerFollowUpEvent" isEqualToString:call.method])
        [self triggerFollowUpEvent:call withResult:result];
    else if ([@"CleverPush#setSubscriptionLanguage" isEqualToString:call.method])
        [self setSubscriptionLanguage:call withResult:result];
    else if ([@"CleverPush#setSubscriptionCountry" isEqualToString:call.method])
        [self setSubscriptionCountry:call withResult:result];
    else if ([@"CleverPush#pushSubscriptionAttributeValue" isEqualToString:call.method])
        [self pushSubscriptionAttributeValue:call withResult:result];
    else if ([@"CleverPush#pullSubscriptionAttributeValue" isEqualToString:call.method])
        [self pullSubscriptionAttributeValue:call withResult:result];
    else if ([@"CleverPush#showAppBanner" isEqualToString:call.method])
        [self showAppBanner:call withResult:result];
    else if ([@"CleverPush#showAppBannerWithClosedHandler" isEqualToString:call.method])
        [self showAppBanner:call withResult:result];
    else if ([@"CleverPush#setMaximumNotificationCount" isEqualToString:call.method])
        [self setMaximumNotificationCount:call withResult:result];
    else if ([@"CleverPush#setNotificationRead" isEqualToString:call.method])
        [self setNotificationRead:call withResult:result];
    else if ([@"CleverPush#getNotificationRead" isEqualToString:call.method])
        [self getNotificationRead:call withResult:result];
    else if ([@"CleverPush#removeNotification" isEqualToString:call.method])
        [self removeNotification:call withResult:result];
    else if ([@"CleverPush#clearNotificationsFromNotificationCenter" isEqualToString:call.method])
        [self clearNotificationsFromNotificationCenter:call withResult:result];
    else if ([@"CleverPush#setHandleUniversalLinksInAppForDomains" isEqualToString:call.method])
        [self setHandleUniversalLinksInAppForDomains:call withResult:result];
    else if ([@"CleverPush#getHandleUniversalLinksInAppForDomains" isEqualToString:call.method])
        [self getHandleUniversalLinksInAppForDomains:call withResult:result];
    else if ([@"CleverPush#setHandleUrlFromSceneDelegate" isEqualToString:call.method])
        [self setHandleUrlFromSceneDelegate:call withResult:result];
    else if ([@"CleverPush#removeAllNotifications" isEqualToString:call.method])
        [self removeAllNotifications:call withResult:result];
    else if ([@"CleverPush#markSubscriptionAsTest" isEqualToString:call.method])
        [self markSubscriptionAsTest:call withResult:result];
    else if ([@"CleverPush#unmarkSubscriptionAsTest" isEqualToString:call.method])
        [self unmarkSubscriptionAsTest:call withResult:result];
    else
        result(FlutterMethodNotImplemented);
}

- (void)initCleverPush:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSString* channelId = call.arguments[@"channelId"];
    BOOL autoRegister = YES;
    if (call.arguments[@"autoRegister"] != nil) {
        autoRegister = [call.arguments[@"autoRegister"] boolValue];
    }

    if (channelId && channelId.length > 0) {
        [[NSUserDefaults standardUserDefaults] setObject:channelId forKey:@"CleverPush_CHANNEL_ID"];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }

    [CleverPush initWithLaunchOptions:self.appLaunchOptions channelId:channelId
           handleNotificationReceived:^(CPNotificationReceivedResult *result) {
        [self handleNotificationReceived:result];
    } handleNotificationOpened:^(CPNotificationOpenedResult *result) {
        if (!self.hasNotificationOpenedHandler) {
          self.coldStartOpenResult = result;
        } else {
          [self handleNotificationOpened:result];
        }
    } handleSubscribed:^(NSString *subscriptionId) {
        [self handleSubscribed:subscriptionId];
    } autoRegister:autoRegister handleInitialized:^(BOOL success, NSString * _Nullable failureMessage) {
        if (success) {
            [self handleInitializationResult:nil success:YES];
        } else {
            NSString *errorMessage = failureMessage ?: @"Initialization failed with unknown error.";
            [self handleInitializationResult:errorMessage success:NO];
        }
    }];

    [CleverPush setAppBannerShownCallback:^(CPAppBanner *appBanner) {
        [self handleAppBannerShown:appBanner];
    }];

    [CleverPush setAppBannerOpenedCallback:^(CPAppBannerAction *action) {
        [self handleAppBannerOpened:action];
    }];
    
    self.dartInitialized = YES;
    [self deliverPendingNotificationEvents];

    result(nil);
}

- (void)subscribe:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    __block BOOL hasCompletedResult = NO;
    void (^completeResult)(id) = ^(id value) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (hasCompletedResult) {
                return;
            }
            hasCompletedResult = YES;
            result(value);
        });
    };

    dispatch_async(dispatch_get_main_queue(), ^{
        [CleverPush subscribe:^(NSString *subscriptionId) {
            [self handleSubscriptionResult:YES subscriptionId:subscriptionId failureMessage:nil];
            completeResult(subscriptionId);
        } failure:^(NSError *error) {
            NSString *errorMessage = error.localizedDescription ?: @"Unknown subscription error";
            [self handleSubscriptionResult:NO subscriptionId:nil failureMessage:errorMessage];
            completeResult(errorMessage);
        }];
    });
}

- (void)unsubscribe:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    __block BOOL hasCompletedResult = NO;
    void (^completeResult)(id) = ^(id value) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (hasCompletedResult) {
                return;
            }
            hasCompletedResult = YES;
            result(value);
        });
    };

    dispatch_async(dispatch_get_main_queue(), ^{
        [CleverPush unsubscribe:^(BOOL success) {
            completeResult([NSNumber numberWithBool:success]);
        }];
    });
}

- (void)isSubscribed:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    BOOL subscribed = [CleverPush isSubscribed];
    result([NSNumber numberWithBool:subscribed]);
}

- (void)areNotificationsEnabled:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush areNotificationsEnabled:^(BOOL enabled) {
        result([NSNumber numberWithBool:enabled]);
    }];
}

- (void)getSubscriptionId:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    __block BOOL hasCompletedResult = NO;
    void (^completeResult)(id) = ^(id value) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (hasCompletedResult) {
                return;
            }
            hasCompletedResult = YES;
            result(value);
        });
    };

    [CleverPush getSubscriptionId:^(NSString *subscriptionId) {
        completeResult(subscriptionId);
    }];
}

- (void)getDeviceToken:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    __block BOOL hasCompletedResult = NO;
    void (^completeResult)(id) = ^(id value) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (hasCompletedResult) {
                return;
            }
            hasCompletedResult = YES;
            result(value);
        });
    };

    [CleverPush getDeviceToken:^(NSString *deviceToken) {
        if (deviceToken != nil && ![deviceToken isKindOfClass:[NSNull class]] &&
            ![deviceToken isEqualToString:@""]) {
            completeResult(deviceToken);
        } else {
            completeResult(@"Device token is null or empty");
        }
    }];
}

- (UIWindow *)keyWindow {
    if (@available(iOS 15.0, *)) {
        UIWindow *keyWindow = self.registrar.viewController.view.window.windowScene.keyWindow;
        if (keyWindow) return keyWindow;
    }

    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            if (windowScene.activationState == UISceneActivationStateForegroundActive) {
                for (UIWindow *window in windowScene.windows) {
                    if (window.isKeyWindow) return window;
                }
            }
        }
    }

    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        if (window.isKeyWindow) return window;
    }
    return nil;
}

- (void)showTopicsDialog:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    dispatch_async(dispatch_get_main_queue(), ^{
        [CleverPush showTopicsDialog:[self keyWindow] callback:^() {
            result(nil);
        }];
    });
}

- (void)getNotifications:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSArray *storedNotifications = [CleverPush getNotifications];
    NSMutableArray *notifications = [NSMutableArray array];
    for (CPNotification *notification in storedNotifications) {
        NSDictionary *dict = [self dictionaryWithPropertiesOfObject:notification];
        [notifications addObject:dict];
    }
    result(notifications);
}

- (void)getNotificationsWithApi:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSMutableArray *remoteNotifications = [NSMutableArray new];
    [CleverPush getNotifications:call.arguments[@"combineWithApi"] callback:^(NSArray *Notifications) {
        for (CPNotification *notification in Notifications) {
            NSDictionary *dict = [self dictionaryWithPropertiesOfObject:notification];
            [remoteNotifications addObject:dict];
        }
        result(remoteNotifications);
    }];
}

- (void)getSubscriptionTopics:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSMutableArray *topicIds = [CleverPush getSubscriptionTopics];
    NSMutableArray *list = [NSMutableArray arrayWithArray:topicIds];
    result(list);
}

- (void)setSubscriptionTopics:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setSubscriptionTopics:call.arguments[@"topics"] onSuccess:^{
        [self handleSubscriptionTopics:nil success:YES];
        result(@YES);
    } onFailure:^(NSError * _Nullable error) {
        NSString *errorMessage = error.localizedDescription ?: @"Failed to set subscription topics";
        [self handleSubscriptionTopics:errorMessage success:NO];
        result(errorMessage);
    }];
}

- (void)getAvailableTopics:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSMutableArray *availableTopics = [NSMutableArray new];
    [CleverPush getAvailableTopics:^(NSArray *channelTopics_) {
        for (CPChannelTopic *topic in channelTopics_) {
            NSDictionary *dict = [self dictionaryWithPropertiesOfObject:topic];
            [availableTopics addObject:dict];
        }
        result(availableTopics);
    }];
}

- (void)getSubscriptionTags:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSArray *tagIds = [CleverPush getSubscriptionTags];
    NSMutableArray *list = [NSMutableArray arrayWithArray:tagIds];
    result(list);
}

- (void)addSubscriptionTag:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush addSubscriptionTag:call.arguments[@"id"] callback:^(NSString *_Nullable tag) {
        result(nil);
    } onFailure:^(NSError * _Nullable error) {
        result(nil);
    }];
}

- (void)addSubscriptionTags:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSArray *tags = call.arguments[@"ids"];
    [CleverPush addSubscriptionTags:tags callback:^(NSArray *addedTags) {
        result(nil);
    }];
}

- (void)removeSubscriptionTag:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush removeSubscriptionTag:call.arguments[@"id"] callback:^(NSString *_Nullable tag) {
        result(nil);
    } onFailure:^(NSError * _Nullable error) {
        result(nil);
    }];
}

- (void)removeSubscriptionTags:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSArray *tags = call.arguments[@"ids"];
    [CleverPush removeSubscriptionTags:tags callback:^(NSArray *removedTags) {
        result(nil);
    }];
}

- (void)pushSubscriptionAttributeValue:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush pushSubscriptionAttributeValue:call.arguments[@"id"] value:call.arguments[@"value"]];
    result(nil);
}

- (void)pullSubscriptionAttributeValue:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush pullSubscriptionAttributeValue:call.arguments[@"id"] value:call.arguments[@"value"]];
    result(nil);
}

- (void)getAvailableTags:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSMutableArray *availableTags = [NSMutableArray new];
    [CleverPush getAvailableTags:^(NSArray *channelTags_) {
        for (CPChannelTag *tag in channelTags_) {
            NSDictionary *dict = [self dictionaryWithPropertiesOfObject:tag];
            [availableTags addObject:dict];
        }
        result(availableTags);
    }];
}

- (void)getSubscriptionAttributes:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSDictionary *attributes = [CleverPush getSubscriptionAttributes];
    result(attributes);
}

- (void)setSubscriptionAttribute:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setSubscriptionAttribute:call.arguments[@"id"] value:call.arguments[@"value"] callback:^{
        result(nil);
    }];
}

- (void)getSubscriptionAttribute:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    result([CleverPush getSubscriptionAttribute:call.arguments[@"id"]]);
}

- (void)removeSubscriptionAttribute:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSString *attributeId = call.arguments[@"id"];
    [CleverPush removeSubscriptionAttribute:attributeId callback:^(NSString * _Nullable attr) {
        result(nil);
    } onFailure:^(NSError * _Nullable error) {
        result(nil);
    }];
}

- (void)removeSubscriptionAttributes:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSArray *ids = call.arguments[@"ids"];
    if (ids == nil) {
        result(nil);
        return;
    }
    [CleverPush removeSubscriptionAttributes:ids];
    result(nil);
}

- (void)getAvailableAttributes:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush getAvailableAttributes:^(NSMutableArray *attributes_) {
        NSMutableArray *availableAttributes = [NSMutableArray new];
        for (NSMutableDictionary *attribute in attributes_) {
            NSMutableDictionary *dict = [NSMutableDictionary new];
            [dict setObject:[attribute objectForKey:@"id"] forKey:@"id"];
            [dict setObject:[attribute objectForKey:@"name"] forKey:@"name"];
            [availableAttributes addObject:dict];
        }
        result(availableAttributes);
    }];
}

- (void)setShowNotificationsInForeground:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setShowNotificationsInForeground:[call.arguments[@"show"] boolValue]];
    result(nil);
}

- (void)setProvisionalNotificationAuthorizationEnabled:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setProvisionalNotificationAuthorizationEnabled:[call.arguments[@"enabled"] boolValue]];
    result(nil);
}
    
- (void)setTrackingConsentRequired:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setTrackingConsentRequired:[call.arguments[@"consentRequired"] boolValue]];
    result(nil);
}

- (void)setTrackingConsent:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setTrackingConsent:[call.arguments[@"hasConsent"] boolValue]];
    result(nil);
}

- (void)setIgnoreDisabledNotificationPermission:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setIgnoreDisabledNotificationPermission:[call.arguments[@"ignore"] boolValue]];
    result(nil);
}

- (void)setAutoRequestNotificationPermission:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setAutoRequestNotificationPermission:[call.arguments[@"autoRequest"] boolValue]];
    result(nil);
}

- (void)enableAppBanners:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush enableAppBanners];
    result(nil);
}

- (void)disableAppBanners:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush disableAppBanners];
    result(nil);
}

- (void)enableDevelopmentMode:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush enableDevelopmentMode];
    result(nil);
}

- (void)setBrandingColor:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setBrandingColor:[UIColor colorWithHexString:call.arguments[@"color"]]];
    result(nil);
}

- (void)initNotificationOpenedHandlerParams {
    self.hasNotificationOpenedHandler = YES;
    if (self.coldStartOpenResult) {
        [self handleNotificationOpened:self.coldStartOpenResult];
        self.coldStartOpenResult = nil;
    }
}

- (void)setLogListener:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setLogListener:^(NSString *message) {
        NSMutableDictionary *resultDict = [NSMutableDictionary new];
        resultDict[@"message"] = message;
        [self invokeMethodOnChannel:@"CleverPush#handleLog" arguments:resultDict];
    }];
    result(nil);
}

- (void)trackPageView:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush trackPageView:call.arguments[@"url"]];
    result(nil);
}

- (void)setAuthorizerToken:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setAuthorizerToken:call.arguments[@"token"]];
    result(nil);
}

- (void)trackEvent:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSString *eventName = call.arguments[@"eventName"];
    NSNumber *amount = call.arguments[@"amount"];
    NSDictionary *properties = call.arguments[@"properties"];
    if (properties != nil) {
        [CleverPush trackEvent:eventName properties:properties];
    } else if (amount != nil) {
        [CleverPush trackEvent:eventName amount:amount];
    } else {
        [CleverPush trackEvent:eventName];
    }
    result(nil);
}

- (void)triggerFollowUpEvent:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush triggerFollowUpEvent:call.arguments[@"eventName"] parameters:call.arguments[@"parameters"]];
    result(nil);
}

- (void)setSubscriptionLanguage:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setSubscriptionLanguage:call.arguments[@"language"]];
    result(nil);
}

- (void)setSubscriptionCountry:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setSubscriptionCountry:call.arguments[@"country"]];
    result(nil);
}

- (void)setMaximumNotificationCount:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush setMaximumNotificationCount:[call.arguments[@"count"] intValue]];
    result(nil);
}

- (void)handleSubscribed:(NSString *)result {
    NSMutableDictionary *resultDict = [NSMutableDictionary new];
    resultDict[@"subscriptionId"] = result;
    [self invokeMethodOnChannel:@"CleverPush#handleSubscribed" arguments:resultDict];
    [self handleSubscriptionResult:YES subscriptionId:result failureMessage:nil];
}

- (void)handleSubscriptionResult:(BOOL)success subscriptionId:(NSString *)subscriptionId failureMessage:(NSString *)failureMessage {
    NSMutableDictionary *resultDict = [NSMutableDictionary new];
    resultDict[@"success"] = @(success);
    resultDict[@"subscriptionId"] = subscriptionId;
    resultDict[@"failureMessage"] = failureMessage;
    [self invokeMethodOnChannel:@"CleverPush#handleSubscriptionResult" arguments:resultDict];
}

- (void)handleNotificationReceived:(CPNotificationReceivedResult *)result {
    NSMutableDictionary *resultDict = [NSMutableDictionary new];
    resultDict[@"notification"] = [self dictionaryWithPropertiesOfObject:result.notification];
    
    if (!self.dartInitialized) {
        if (!self.pendingNotificationEvents) {
            self.pendingNotificationEvents = [NSMutableArray new];
        }
        [self.pendingNotificationEvents addObject:resultDict];
        return;
    }

    [self invokeMethodOnChannel:@"CleverPush#handleNotificationReceived" arguments:resultDict];
}

- (void)deliverPendingNotificationEvents {
    if (!self.pendingNotificationEvents || self.pendingNotificationEvents.count == 0) return;
    NSArray *events = [self.pendingNotificationEvents copy];
    [self.pendingNotificationEvents removeAllObjects];
    for (NSDictionary *dict in events) {
        [self invokeMethodOnChannel:@"CleverPush#handleNotificationReceived" arguments:dict];
    }
}

- (BOOL)application:(UIApplication *)application didReceiveRemoteNotification:(NSDictionary *)userInfo fetchCompletionHandler:(void (^)(UIBackgroundFetchResult))completionHandler {
    if ([CleverPush channelId]) {
        BOOL startedBackgroundJob = [CleverPush handleSilentNotificationReceived:application UserInfo:userInfo completionHandler:completionHandler];
        if (!startedBackgroundJob) {
            completionHandler(UIBackgroundFetchResultNoData);
        }
        return YES;
    } else {
        completionHandler(UIBackgroundFetchResultNoData);
        return NO;
    }
}

- (void)handleNotificationOpened:(CPNotificationOpenedResult *)result {
    NSMutableDictionary *resultDict = [NSMutableDictionary new];
    resultDict[@"notification"] = [self dictionaryWithPropertiesOfObject:result.notification];
    [self invokeMethodOnChannel:@"CleverPush#handleNotificationOpened" arguments:resultDict];
}

- (void)handleAppBannerShown:(CPAppBanner *)appBanner {
    NSMutableDictionary *resultDict = [NSMutableDictionary new];
    resultDict[@"appBanner"] = [self dictionaryWithPropertiesOfObject:appBanner];
    [self invokeMethodOnChannel:@"CleverPush#handleAppBannerShown" arguments:resultDict];
}

- (void)handleAppBannerOpened:(CPAppBannerAction *)action {
    NSMutableDictionary *resultDict = [NSMutableDictionary new];
    resultDict[@"action"] = [self dictionaryWithPropertiesOfObject:action];
    [self invokeMethodOnChannel:@"CleverPush#handleAppBannerOpened" arguments:resultDict];
}

- (void)handleInitializationResult:(NSString *)failureMessage success:(BOOL)success {
    NSMutableDictionary *resultDict = [NSMutableDictionary new];
    resultDict[@"failureMessage"] = failureMessage;
    resultDict[@"success"] = @(success);
    [self invokeMethodOnChannel:@"CleverPush#handleInitialized" arguments:resultDict];
}

- (void)handleSubscriptionTopics:(NSString *)failureMessage success:(BOOL)success {
    NSMutableDictionary *resultDict = [NSMutableDictionary new];
    resultDict[@"failureMessage"] = failureMessage;
    resultDict[@"success"] = @(success);
    [self invokeMethodOnChannel:@"CleverPush#handleSubscriptionTopics" arguments:resultDict];
}

- (void)showAppBanner:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    if ([call.method isEqualToString:@"CleverPush#showAppBannerWithClosedHandler"]) {
        [CleverPush showAppBanner:call.arguments[@"id"] appBannerClosedCallback:^{
            result(nil);
        }];
    } else {
        [CleverPush showAppBanner:call.arguments[@"id"]];
        result(nil);
    }
}

- (void)setNotificationRead:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSString *notificationId = call.arguments[@"notificationId"];
    BOOL read = [call.arguments[@"read"] boolValue];

    [CleverPush setNotificationRead:notificationId read:read];
    result(nil);
}

- (void)getNotificationRead:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSString *notificationId = call.arguments[@"notificationId"];
    BOOL notificationRead = [CleverPush getNotificationRead:notificationId];
    result([NSNumber numberWithBool:notificationRead]);
}

- (void)removeNotification:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSString *notificationId = call.arguments[@"notificationId"];
    BOOL removeFromCenter = NO;
    if (call.arguments[@"removeFromNotificationCenter"] != nil) {
        removeFromCenter = [call.arguments[@"removeFromNotificationCenter"] boolValue];
    }
    [CleverPush removeNotification:notificationId removeFromNotificationCenter:removeFromCenter];
    result(nil);
}

- (void)clearNotificationsFromNotificationCenter:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    dispatch_async(dispatch_get_main_queue(), ^{
        UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
        [center removeAllDeliveredNotifications];
        result(nil);
    });
}

- (void)setHandleUniversalLinksInAppForDomains:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    id domainsArg = call.arguments[@"domains"];
    NSArray<NSString *> *domains = nil;
    if (domainsArg != nil && ![domainsArg isKindOfClass:[NSNull class]]) {
        domains = (NSArray<NSString *> *)domainsArg;
    }
    [CleverPush setHandleUniversalLinksInAppForDomains:domains];
    result(nil);
}

- (void)getHandleUniversalLinksInAppForDomains:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    NSArray<NSString *> *domains = [CleverPush getHandleUniversalLinksInAppForDomains];
    result(domains);
}

- (void)setHandleUrlFromSceneDelegate:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    BOOL handleFromSceneDelegate = [call.arguments[@"handleFromSceneDelegate"] boolValue];
    [CleverPush setHandleUrlFromSceneDelegate:handleFromSceneDelegate];
    result(nil);
}

- (void)removeAllNotifications:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush removeAllNotifications];
    result(nil);
}

- (void)markSubscriptionAsTest:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush markSubscriptionAsTestOnSuccess:^(NSDictionary * _Nullable res) {
        result(nil);
    } onFailure:^(NSError * _Nullable error) {
        result(nil);
    }];
}

- (void)unmarkSubscriptionAsTest:(FlutterMethodCall *)call withResult:(FlutterResult)result {
    [CleverPush unmarkSubscriptionAsTestOnSuccess:^(NSDictionary * _Nullable res) {
        result(nil);
    } onFailure:^(NSError * _Nullable error) {
        result(nil);
    }];
}

- (NSDictionary *)dictionaryWithPropertiesOfObject:(id)obj {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];

    unsigned count;
    objc_property_t *properties = class_copyPropertyList([obj class], &count);

    for (int i = 0; i < count; i++) {
        NSString *key = [NSString stringWithUTF8String:property_getName(properties[i])];
        id object = [obj valueForKey:key];

        if (object) {
            if ([object isKindOfClass:[NSArray class]]) {
                NSMutableArray *subObj = [NSMutableArray array];
                for (id o in object) {
                    if ([o isKindOfClass:[NSDictionary class]]) {
                        [subObj addObject:o];
                    } else {
                        [subObj addObject:[self dictionaryWithPropertiesOfObject:o]];
                    }
                }
                dict[key] = subObj;
            } else if (
                    [object isKindOfClass:[NSString class]]
                    || [object isKindOfClass:[NSNumber class]]
                    || [object isKindOfClass:[NSDictionary class]]
                    ) {
                dict[key] = object;
            } else if ([object isKindOfClass:[NSDate class]]) {
                NSDateFormatter *dateFormatter = [[NSDateFormatter alloc] init];
                [dateFormatter setLocale:[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"]];
                [dateFormatter setDateFormat:@"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"];
                [dateFormatter setTimeZone:[NSTimeZone timeZoneWithAbbreviation:@"UTC"]];
                NSString *convertedDateString = [dateFormatter stringFromDate:[obj valueForKey:key]];
                [dict setObject:convertedDateString forKey:key];
            } else if ([object isKindOfClass:[NSURL class]]) {
                dict[key] = [object absoluteString];
            }
        }
    }
    free(properties);
    return [NSDictionary dictionaryWithDictionary:dict];
}

@end
