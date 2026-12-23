//
//  WQMProjectLinks.h
//  WQManager
//
//  项目自身的 GitHub 地址集中在这里，换账号/组织时只改这一处。
//

#ifndef WQMProjectLinks_h
#define WQMProjectLinks_h

#define WQM_REPOSITORY_OWNER @"hseons"
#ifdef HD_MANAGER
/// 界面上显示的 App 名；文案里的 {APP} 由 WQMLanguageManager 换成它。
#define WQM_APP_NAME @"HDmanager"
#define WQM_REPOSITORY_NAME @"HDManager"
/// 本 App 注册的 URL scheme；分享扩展回跳和迁移码都用它。
#define WQM_URL_SCHEME @"hdmanager"
#else
#define WQM_APP_NAME @"WQManager"
#define WQM_REPOSITORY_NAME @"WQManager"
#define WQM_URL_SCHEME @"wqmanager"
#endif
#define WQM_REPOSITORY_SLUG WQM_REPOSITORY_OWNER @"/" WQM_REPOSITORY_NAME
#define WQM_REPOSITORY_URL @"https://github.com/" WQM_REPOSITORY_SLUG
#define WQM_REPOSITORY_RELEASES_URL WQM_REPOSITORY_URL @"/releases"
#define WQM_REPOSITORY_LATEST_RELEASE_API @"https://api.github.com/repos/" WQM_REPOSITORY_SLUG @"/releases/latest"
#define WQM_TELEGRAM_CHANNEL_URL @"https://t.me/TheBallnow"

#endif
