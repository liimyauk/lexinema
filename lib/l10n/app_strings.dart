/// 本地化字符串门面（locale-aware strings）。
///
/// 数据源是 `lib/l10n/app_{zh,en}.arb`（`flutter gen-l10n` 生成
/// `generated/app_localizations.dart`）。这里把生成的 [AppLocalizations]
/// 按语言缓存成一组静态 getter，好处是：
///
/// * 既有 `S.xxx` 调用点无需改用 `AppLocalizations.of(context)`，改动面最小；
/// * 服务层（异常/提示文案）没有 `BuildContext` 也能取到当前语言文案；
/// * 语言切换由 `LexinemaApp` / `LexinemaSubApp` 在 build 首行
///   `S.useLocale(resolveAppLocale(...))` 驱动（`settings.language` 求值后同步）。
///
/// 默认语言为简体中文（与原版在本机的实际表现一致），测试无需注入 locale。
library;

import 'dart:ui' show Locale;

import 'generated/app_localizations.dart';

class S {
  S._();

  static Locale _locale = const Locale('zh');
  static AppLocalizations _l = lookupAppLocalizations(_locale);

  /// 当前生效的语言（只区分 zh / en，与 ARB 支持集一致）。
  static Locale get locale => _locale;

  /// 当前语言的字符串表（测试可直接断言）。
  static AppLocalizations get strings => _l;

  /// 测试注入：设成 zh 后所有 `useLocale` 都被固定为中文。
  static Locale? debugLocaleOverride;

  /// 切换语言并刷新字符串表（幂等；非 zh/en 归一化为 zh）。
  static void useLocale(Locale locale) {
    final effective = debugLocaleOverride ?? locale;
    final next = effective.languageCode == 'en'
        ? const Locale('en')
        : const Locale('zh');
    if (next == _locale) return;
    _locale = next;
    _l = lookupAppLocalizations(next);
  }

  static String get videos => _l.videos;

  static String get favorites => _l.favorites;

  static String get search => _l.search;

  static String get servers => _l.servers;

  static String get files => _l.files;

  static String get settings => _l.settings;

  static String get tabAll => _l.tabAll;

  static String get tabContinue => _l.tabContinue;

  static String get tabRecent => _l.tabRecent;

  static String get emptyVideos => _l.emptyVideos;

  static String get emptyFavorites => _l.emptyFavorites;

  static String get noServers => _l.noServers;

  static String get noFileSources => _l.noFileSources;

  static String get emptyHere => _l.emptyHere;

  static String get noVideosInDir => _l.noVideosInDir;

  static String get fileGone => _l.fileGone;

  static String get searchInAllSources => _l.searchInAllSources;

  static String get searchInServer => _l.searchInServer;

  static String get searchInFolder => _l.searchInFolder;

  static String get browseByFolder => _l.browseByFolder;

  static String get viewAsGrid => _l.viewAsGrid;

  static String get viewAsList => _l.viewAsList;

  static String get playFromStart => _l.playFromStart;

  static String get markWatched => _l.markWatched;

  static String get markUnwatched => _l.markUnwatched;

  static String get addFavorite => _l.addFavorite;

  static String get removeFavorite => _l.removeFavorite;

  static String get moveToTop => _l.moveToTop;

  static String get removeFromList => _l.removeFromList;

  static String get rescan => _l.rescan;

  static String get addFolder => _l.addFolder;

  static String get addFile => _l.addFile;

  static String get openFolder => _l.openFolder;

  static String get chooseFolder => _l.chooseFolder;

  static String get chooseFile => _l.chooseFile;

  static String get confirmDelete => _l.confirmDelete;

  static String get fileRemovedFromDisk => _l.fileRemovedFromDisk;

  static String get learningBarTitle => _l.learningBarTitle;

  static String get playSpeed => _l.playSpeed;

  static String get rewind => _l.rewind;

  static String get fastForward => _l.fastForward;

  static String get mute => _l.mute;

  static String get unmute => _l.unmute;

  static String get fullscreen => _l.fullscreen;

  static String get exitFullscreen => _l.exitFullscreen;

  static String get playlist => _l.playlist;

  static String get skipIntro => _l.skipIntro;

  static String get skipCredits => _l.skipCredits;

  static String get skipSegmentsTitle => _l.skipSegmentsTitle;

  static String get introSkipMode => _l.introSkipMode;

  static String get creditsSkipMode => _l.creditsSkipMode;

  static String get skipModeOff => _l.skipModeOff;

  static String get skipModeShowButton => _l.skipModeShowButton;

  static String get skipModeAutoDetect => _l.skipModeAutoDetect;

  static String get skipModeAutoSkip => _l.skipModeAutoSkip;

  static String get showNetworkSpeed => _l.showNetworkSpeed;

  static String get showNetworkSpeedHint => _l.showNetworkSpeedHint;

  static String get revealInFileManager => _l.revealInFileManager;

  static String get serverUnreachableAll => _l.serverUnreachableAll;

  static String get addressFailoverHint => _l.addressFailoverHint;

  static String get advancedOptions => _l.advancedOptions;

  static String get preferredAddress => _l.preferredAddress;

  static String get manualInput => _l.manualInput;

  static String get preferredAddressAuto => _l.preferredAddressAuto;

  static String get downloadAction => _l.downloadAction;

  static String get cancelDownload => _l.cancelDownload;

  static String get installUpdate => _l.installUpdate;

  static String get installUpdateConfirm => _l.installUpdateConfirm;

  static String get updateDownloadedAwaitingInstall =>
      _l.updateDownloadedAwaitingInstall;

  static String get downloadingUpdates => _l.downloadingUpdates;

  static String get preparingUpdate => _l.preparingUpdate;

  static String get installingUpdate => _l.installingUpdate;

  static String get verifyingUpdate => _l.verifyingUpdate;

  static String get updateIncompleteHint => _l.updateIncompleteHint;

  static String get downloadFailed => _l.downloadFailed;

  static String get later => _l.later;

  static String get editAction => _l.editAction;

  static String get plexPinWaiting => _l.plexPinWaiting;

  static String get plexPinDone => _l.plexPinDone;

  static String get plexPinOpenPage => _l.plexPinOpenPage;

  static String get fieldRequired => _l.fieldRequired;

  static String get invalidPort => _l.invalidPort;

  static String get invalidAddress => _l.invalidAddress;

  static String get showSkipIntroButton => _l.showSkipIntroButton;

  static String get subtitleList => _l.subtitleList;

  static String get showSubtitleList => _l.showSubtitleList;

  static String get hideSubtitleList => _l.hideSubtitleList;

  static String get previousSentence => _l.previousSentence;

  static String get nextSentence => _l.nextSentence;

  static String get addLocalSubtitle => _l.addLocalSubtitle;

  static String get disableSubtitle => _l.disableSubtitle;

  static String get noSubtitles => _l.noSubtitles;

  static String get audioTracks => _l.audioTracks;

  static String get chapters => _l.chapters;

  static String get playbackMode => _l.playbackMode;

  // 播放器齿轮面板 / 播放详情面板（原版 1.1.1 真机文案，2026-10-25 取证）。
  static String get smallWindow => _l.smallWindow;
  static String get playbackDetails => _l.playbackDetails;
  static String get playerKernel => _l.playerKernel;
  static String get protocol => _l.protocol;
  static String get format => _l.format;
  static String get fileSize => _l.fileSize;
  static String get bitrate => _l.bitrate;
  static String get resolution => _l.resolution;
  static String get encoding => _l.encoding;
  static String get bitDepth => _l.bitDepth;
  static String get subtitleOffset => _l.subtitleOffset;

  static String get loadingSubtitle => _l.loadingSubtitle;

  static String get noChapters => _l.noChapters;

  static String get playerFitWindow => _l.playerFitWindow;

  static String get videoFillWindow => _l.videoFillWindow;

  static String get volumeBoost => _l.volumeBoost;

  static String get progressPreview => _l.progressPreview;

  static String get showControlsOnMove => _l.showControlsOnMove;

  static String get resumeOnMouseLeave => _l.resumeOnMouseLeave;

  static String get videoRange => _l.videoRange;

  static String get codec => _l.codec;

  static String get cannotSeek => _l.cannotSeek;

  static String get unexpectedPlayerError => _l.unexpectedPlayerError;

  static String get translateSelection => _l.translateSelection;

  static String get speakSelection => _l.speakSelection;

  static String get playPronunciation => _l.playPronunciation;

  static String get learningEnglishOnly => _l.learningEnglishOnly;

  static String get queryDictAndPause => _l.queryDictAndPause;

  static String get translationLanguage => _l.translationLanguage;

  static String get subtitleStyle => _l.subtitleStyle;

  static String get opacity => _l.opacity;

  static String get searchSubtitle => _l.searchSubtitle;

  static String get subtitlePreview => _l.subtitlePreview;

  static String get dictionary => _l.dictionary;

  static String get readAloudOriginal => _l.readAloudOriginal;

  static String get readAloudTranslation => _l.readAloudTranslation;

  static String get translating => _l.translating;

  static String get translateFailed => _l.translateFailed;

  static String get dictLookupFailed => _l.dictLookupFailed;

  static String get noDictionaryResult => _l.noDictionaryResult;

  static String get lookingUp => _l.lookingUp;

  static String get followSystem => _l.followSystem;

  static String get zhCN => _l.zhCN;

  static String get imageCache => _l.imageCache;

  static String get clearImageCache => _l.clearImageCache;

  static String get imageCacheCleared => _l.imageCacheCleared;

  static String get postersRedownload => _l.postersRedownload;

  static String get checkUpdates => _l.checkUpdates;

  static String get autoCheckUpdates => _l.autoCheckUpdates;

  static String get autoDownloadUpdates => _l.autoDownloadUpdates;

  static String get currentVersion => _l.currentVersion;

  static String get lastCheck => _l.lastCheck;

  static String get upToDate => _l.upToDate;

  static String get updateAvailable => _l.updateAvailable;

  static String get skipThisVersion => _l.skipThisVersion;

  static String get remindLater => _l.remindLater;

  static String get checkingUpdates => _l.checkingUpdates;

  static String get checkingUpdatesEllipsis => _l.checkingUpdatesEllipsis;

  static String get latestVersion => _l.latestVersion;

  static String get noReleaseNotes => _l.noReleaseNotes;

  static String get sendAnonymousUsage => _l.sendAnonymousUsage;

  static String get anonymousExplain => _l.anonymousExplain;

  static String get openSourceLicenses => _l.openSourceLicenses;

  static String get thirdPartyComponents => _l.thirdPartyComponents;

  static String get feedback => _l.feedback;

  static String get cannotOpenLogDir => _l.cannotOpenLogDir;

  static String get moreSettings => _l.moreSettings;

  static String get serverAddress => _l.serverAddress;

  static String get duplicateSource => _l.duplicateSource;

  static String get cannotConnectSource => _l.cannotConnectSource;

  static String get sourceUnavailable => _l.sourceUnavailable;

  static String get serverUnavailable => _l.serverUnavailable;

  static String get sourceNoVideos => _l.sourceNoVideos;

  static String get serverNoFavorites => _l.serverNoFavorites;

  static String get expandServers => _l.expandServers;

  static String get collapseServers => _l.collapseServers;

  static String get expandFiles => _l.expandFiles;

  static String get collapseFiles => _l.collapseFiles;

  static String get settingsGeneral => _l.settingsGeneral;

  static String get settingsPlay => _l.settingsPlay;

  static String get settingsExtensions => _l.settingsExtensions;

  static String get settingsAbout => _l.settingsAbout;

  static String get appearance => _l.appearance;

  static String get theme => _l.theme;

  static String get themeLight => _l.themeLight;

  static String get themeDark => _l.themeDark;

  static String get accentColor => _l.accentColor;

  static String get accentBlue => _l.accentBlue;

  static String get accentPurple => _l.accentPurple;

  static String get accentPink => _l.accentPink;

  static String get accentRed => _l.accentRed;

  static String get accentOrange => _l.accentOrange;

  static String get accentGreen => _l.accentGreen;

  static String get language => _l.language;

  static String get languageEnglish => _l.languageEnglish;

  static String get languageChinese => _l.languageChinese;

  static String get storage => _l.storage;

  static String get used => _l.used;

  static String get clearCache => _l.clearCache;

  static String get logs => _l.logs;

  static String get openDirectory => _l.openDirectory;

  static String get logDirUnavailable => _l.logDirUnavailable;

  static String get playerSection => _l.playerSection;

  static String get skipIntroHint => _l.skipIntroHint;

  static String get progressPreviewHint => _l.progressPreviewHint;

  static String get edgeControls => _l.edgeControls;

  static String get edgeControlsHint => _l.edgeControlsHint;

  static String get playerFitWindowHint => _l.playerFitWindowHint;

  static String get subtitles => _l.subtitles;

  static String get preferredSubtitleLanguage => _l.preferredSubtitleLanguage;

  static String get preferredSubtitleHint => _l.preferredSubtitleHint;

  static String get subtitleAuto => _l.subtitleAuto;

  static String get subtitleChineseTraditional => _l.subtitleChineseTraditional;

  static String get subtitleJapanese => _l.subtitleJapanese;

  static String get subtitleKorean => _l.subtitleKorean;

  static String get learningSection => _l.learningSection;

  static String get enable => _l.enable;

  static String get hoverLookup => _l.hoverLookup;

  static String get hoverLookupHint => _l.hoverLookupHint;

  static String get sentenceNavigation => _l.sentenceNavigation;

  static String get sentenceNavigationHint => _l.sentenceNavigationHint;

  static String get subtitleListHint => _l.subtitleListHint;

  static String get resetDefaults => _l.resetDefaults;

  static String get subtitlePreviewOriginal => _l.subtitlePreviewOriginal;

  static String get subtitleOriginal => _l.subtitleOriginal;

  static String get subtitleTranslation => _l.subtitleTranslation;

  static String get color => _l.color;

  static String get fontSize => _l.fontSize;

  static String get fontWeight => _l.fontWeight;

  static String get background => _l.background;

  static String get backgroundHint => _l.backgroundHint;

  static String get seasons => _l.seasons;

  static String get episodesLabel => _l.episodesLabel;

  static String get noEpisodes => _l.noEpisodes;

  static String get episodeLoadFailed => _l.episodeLoadFailed;

  static String get overviewSection => _l.overviewSection;

  static String get castSection => _l.castSection;

  static String get similarSection => _l.similarSection;

  static String get resumePlayback => _l.resumePlayback;

  static String get directorLabel => _l.directorLabel;

  static String get writerLabel => _l.writerLabel;

  static String get producerLabel => _l.producerLabel;

  static String get guestActorLabel => _l.guestActorLabel;

  static String get actorLabel => _l.actorLabel;

  static String get noCast => _l.noCast;

  static String get noSimilar => _l.noSimilar;

  static String get detailLoadFailed => _l.detailLoadFailed;

  static String get noPersonItems => _l.noPersonItems;

  static String get softwareUpdate => _l.softwareUpdate;

  static String get neverChecked => _l.neverChecked;

  static String get updateCheckFailed => _l.updateCheckFailed;

  static String get support => _l.support;

  static String get telegram => _l.telegram;

  static String get github => _l.github;

  static String get website => _l.website;

  static String get view => _l.view;

  static String get cannotOpenBrowser => _l.cannotOpenBrowser;

  static String get supportTelegramUrl => _l.supportTelegramUrl;

  static String get supportGithubUrl => _l.supportGithubUrl;

  static String get supportIssuesUrl => _l.supportIssuesUrl;

  static String get supportWebsiteUrl => _l.supportWebsiteUrl;

  static String get privacySection => _l.privacySection;

  static String get privacyExplain => _l.privacyExplain;

  static String get manageServers => _l.manageServers;

  static String get emptyFavoritesContent => _l.emptyFavoritesContent;

  static String openFailed(String error) => _l.openFailed(error);

  static String get fileSources => _l.fileSources;

  static String get scanLocalFolder => _l.scanLocalFolder;

  static String scannedVideos(String count) => _l.scannedVideos(count);

  static String get flatAllFiles => _l.flatAllFiles;

  static String get embyBrowseHint => _l.embyBrowseHint;

  static String get viewMenu => _l.viewMenu;

  static String get flatRecursive => _l.flatRecursive;

  static String layoutWith(String layout) => _l.layoutWith(layout);

  static String get layoutGrid => _l.layoutGrid;

  static String get layoutList => _l.layoutList;

  static String get toggleGridList => _l.toggleGridList;

  static String get sortByName => _l.sortByName;

  static String get sortBySize => _l.sortBySize;

  static String get sortByDate => _l.sortByDate;

  static String get sortDescending => _l.sortDescending;

  static String get sortAscending => _l.sortAscending;

  static String get back => _l.back;

  static String get retry => _l.retry;

  static String get play => _l.play;

  static String get favoriteAction => _l.favoriteAction;

  static String get unfavoriteAction => _l.unfavoriteAction;

  static String get unwatchedAction => _l.unwatchedAction;

  static String hoursDuration(String hours) => _l.hoursDuration(hours);

  static String hoursMinutesDuration(String hours, String minutes) => _l.hoursMinutesDuration(hours, minutes);

  static String minutesDuration(String minutes) => _l.minutesDuration(minutes);

  static String seasonTitle(String season) => _l.seasonTitle(season);

  static String episodesCount(String count) => _l.episodesCount(count);

  static String get vocabBook => _l.vocabBook;

  static String get noAudioTracks => _l.noAudioTracks;

  static String get emptyQueue => _l.emptyQueue;

  static String get close => _l.close;

  static String get alreadyInVocab => _l.alreadyInVocab;

  static String get addToVocab => _l.addToVocab;

  static String audioTrackN(String index) => _l.audioTrackN(index);

  static String subtitleTrackN(String index) => _l.subtitleTrackN(index);

  static String chapterN(String index) => _l.chapterN(index);

  static String playlistWithCount(String count) => _l.playlistWithCount(count);

  static String get cannotConnectSourceHint => _l.cannotConnectSourceHint;

  static String get relogin => _l.relogin;

  static String get refresh => _l.refresh;

  static String get libraryTab => _l.libraryTab;

  static String get noMatches => _l.noMatches;

  static String get emptyLibraryFilter => _l.emptyLibraryFilter;

  static String get addSourceDialog => _l.addSourceDialog;

  static String signedInTo(String name) => _l.signedInTo(name);

  static String get noSourcesHint => _l.noSourcesHint;

  static String get signIn => _l.signIn;

  static String get signedOut => _l.signedOut;

  static String get signOut => _l.signOut;

  static String addSourceKind(String kind) => _l.addSourceKind(kind);

  static String get displayName => _l.displayName;

  static String get hostField => _l.hostField;

  static String get rootPath => _l.rootPath;

  static String get shareName => _l.shareName;

  static String get exportPath => _l.exportPath;

  static String get portField => _l.portField;

  static String get usernameOptional => _l.usernameOptional;

  static String get plexTokenField => _l.plexTokenField;

  static String get passwordOptional => _l.passwordOptional;

  static String get cancel => _l.cancel;

  static String get save => _l.save;

  static String vocabTitle(String count) => _l.vocabTitle(count);

  static String get vocabEmptyHint => _l.vocabEmptyHint;

  static String get speak => _l.speak;

  static String get delete => _l.delete;

  static String get playableExtNote => _l.playableExtNote;

  static String get sourceKindLocal => _l.sourceKindLocal;

  static String get sourceKindRemoteFiles => _l.sourceKindRemoteFiles;

  static String get phoneticUk => _l.phoneticUk;

  static String get phoneticUs => _l.phoneticUs;

  static String get selectMediaFolder => _l.selectMediaFolder;

  static String get loginRejected => _l.loginRejected;

  static String get loginExpired => _l.loginExpired;

  static String get reloginRequired => _l.reloginRequired;

  static String openLogDirFailed(String path) => _l.openLogDirFailed(path);

  static String usedSpace(String size) => _l.usedSpace(size);

  static String versionLabel(String version) => _l.versionLabel(version);

  static String lastCheckLabel(String value) => _l.lastCheckLabel(value);

  static String latestVersionWith(String version) => _l.latestVersionWith(version);

  static String currentVersionWith(String version) => _l.currentVersionWith(version);

  static String get subtitleChineseSimplified => _l.subtitleChineseSimplified;

  static String get playbackSequential => _l.playbackSequential;

  static String get playbackListLoop => _l.playbackListLoop;

  static String get playbackSingleLoop => _l.playbackSingleLoop;

  static String get playbackSingleOnce => _l.playbackSingleOnce;

  static String get cacheFollowLearning => _l.cacheFollowLearning;

  static String get cacheAlways => _l.cacheAlways;

  static String get cacheOff => _l.cacheOff;

  static String get unknownSource => _l.unknownSource;

  static String get serverAddressWebdav => _l.serverAddressWebdav;

  static String get serverAddressEmby => _l.serverAddressEmby;

  static String get serverAddressPlex => _l.serverAddressPlex;

  static String get tabMovies => _l.tabMovies;

  static String get tabShows => _l.tabShows;

  static String get sort => _l.sort;

  static String get add => _l.add;

  static String get emptyServersHint => _l.emptyServersHint;

  static String get emptyFileSourcesHint => _l.emptyFileSourcesHint;

  static String get localFolder => _l.localFolder;

  // ---------- P17:首页结构 / 排序筛选（原版契约词条） ----------

  static String get home => _l.home;

  static String get nextUpSection => _l.nextUpSection;

  static String get myMedia => _l.myMedia;

  static String get viewAll => _l.viewAll;

  static String get sortAsc => _l.sortAsc;

  static String get sortDesc => _l.sortDesc;

  static String get sortNameLabel => _l.sortNameLabel;

  static String get sortDateAdded => _l.sortDateAdded;

  static String get sortReleaseDate => _l.sortReleaseDate;

  static String get sortYearLabel => _l.sortYearLabel;

  static String get sortCommunityRating => _l.sortCommunityRating;

  static String get sortCriticRating => _l.sortCriticRating;

  static String get sortRuntime => _l.sortRuntime;

  static String get sortRandom => _l.sortRandom;

  static String get filter => _l.filter;

  static String get clearFilters => _l.clearFilters;

  static String get filterGenre => _l.filterGenre;

  static String get filterYear => _l.filterYear;

  static String get filterOfficialRating => _l.filterOfficialRating;

  static String get filterPlayState => _l.filterPlayState;

  static String get playedLabel => _l.playedLabel;

  static String get unplayedLabel => _l.unplayedLabel;

  static String get loadMore => _l.loadMore;

  static String get loadMoreFailed => _l.loadMoreFailed;

  static String get hideFromSidebar => _l.hideFromSidebar;

  static String get showInSidebar => _l.showInSidebar;

  // ---------- P19.5:弹幕设置（1.2.0 契约词条） ----------

  /// 设置窗口导航「弹幕」（1.2.0 起独立页签，与 通用/播放/扩展/关于 平级）。
  static String get danmaku => _l.danmaku;

  static String get danmakuSettings => _l.danmakuSettings;

  static String get danmakuSearch => _l.danmakuSearch;

  static String get danmakuAdd => _l.danmakuAdd;

  static String get danmakuNotLoaded => _l.danmakuNotLoaded;

  static String get danmakuLoading => _l.danmakuLoading;

  static String get danmakuLoadFailed => _l.danmakuLoadFailed;

  static String danmakuLoadedCount(int count) => _l.danmakuLoadedCount(count);

  static String get danmakuUnparseableFile => _l.danmakuUnparseableFile;

  static String get danmakuEmpty => _l.danmakuEmpty;

  static String get danmakuSearchHint => _l.danmakuSearchHint;

  static String get enableDanmaku => _l.enableDanmaku;

  static String get danmakuEnableHint => _l.danmakuEnableHint;

  static String get danmakuType => _l.danmakuType;

  static String get danmakuScroll => _l.danmakuScroll;

  static String get danmakuTop => _l.danmakuTop;

  static String get danmakuBottom => _l.danmakuBottom;

  static String get danmakuFixed => _l.danmakuFixed;

  static String get danmakuColored => _l.danmakuColored;

  static String get danmakuSpeed => _l.danmakuSpeed;

  static String get danmakuArea => _l.danmakuArea;

  static String get danmakuFontSize => _l.danmakuFontSize;

  static String get danmakuConversion => _l.danmakuConversion;

  static String get danmakuBlockRulesTitle => _l.danmakuBlockRulesTitle;

  static String get danmakuBlockRulesHint => _l.danmakuBlockRulesHint;

  // ---------- 1.2.0 播放器面补充（画面比例 / 弹幕偏移与接口 / 锁定控制） ----------

  static String get videoFit => _l.videoFit;

  static String get videoFitContain => _l.videoFitContain;

  static String get videoFitCover => _l.videoFitCover;

  static String get videoFitStretch => _l.videoFitStretch;

  static String get danmakuOffsetTitle => _l.danmakuOffsetTitle;

  static String get danmakuEdit => _l.danmakuEdit;

  static String get danmakuDelete => _l.danmakuDelete;

  static String get danmakuNotConfigured => _l.danmakuNotConfigured;

  static String get danmakuApiList => _l.danmakuApiList;

  static String get danmakuApiHint => _l.danmakuApiHint;

  static String get danmakuApiUrl => _l.danmakuApiUrl;

  static String get danmakuApiName => _l.danmakuApiName;

  static String get danmakuApiTest => _l.danmakuApiTest;

  static String get danmakuApiTestOk => _l.danmakuApiTestOk;

  static String get danmakuApiTestFailed => _l.danmakuApiTestFailed;

  static String get danmakuNoApi => _l.danmakuNoApi;

  static String get danmakuSearchSeason => _l.danmakuSearchSeason;

  static String get danmakuSearchEpisode => _l.danmakuSearchEpisode;

  static String get danmakuSearchAnime => _l.danmakuSearchAnime;

  static String get danmakuSelectFailed => _l.danmakuSelectFailed;

  static String get lockControls => _l.lockControls;

  static String get unlockControls => _l.unlockControls;

  // ---------- 播放器字幕样式（1.2.0 player_subtitle_style_*） ----------

  static String get previousEpisode => _l.previousEpisode;

  static String get nextEpisode => _l.nextEpisode;

  static String get playerSubtitleStyle => _l.playerSubtitleStyle;

  static String get playerSubtitleFontColor => _l.playerSubtitleFontColor;

  static String get playerSubtitleBackground => _l.playerSubtitleBackground;

  static String get playerSubtitleScale => _l.playerSubtitleScale;

  static String get playerSubtitlePosition => _l.playerSubtitlePosition;

  static String get playerSubtitleAssOverride => _l.playerSubtitleAssOverride;

  static String get playerSubtitleAssOverrideHint =>
      _l.playerSubtitleAssOverrideHint;
}
