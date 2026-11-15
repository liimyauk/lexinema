import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
      : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
    delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh')
  ];

  /// No description provided for @videos.
  ///
  /// In zh, this message translates to:
  /// **'视频'**
  String get videos;

  /// No description provided for @favorites.
  ///
  /// In zh, this message translates to:
  /// **'收藏'**
  String get favorites;

  /// No description provided for @search.
  ///
  /// In zh, this message translates to:
  /// **'搜索'**
  String get search;

  /// No description provided for @servers.
  ///
  /// In zh, this message translates to:
  /// **'服务器'**
  String get servers;

  /// No description provided for @files.
  ///
  /// In zh, this message translates to:
  /// **'文件'**
  String get files;

  /// No description provided for @settings.
  ///
  /// In zh, this message translates to:
  /// **'设置'**
  String get settings;

  /// No description provided for @tabAll.
  ///
  /// In zh, this message translates to:
  /// **'全部'**
  String get tabAll;

  /// No description provided for @tabContinue.
  ///
  /// In zh, this message translates to:
  /// **'继续观看'**
  String get tabContinue;

  /// No description provided for @tabRecent.
  ///
  /// In zh, this message translates to:
  /// **'最近添加'**
  String get tabRecent;

  /// No description provided for @emptyVideos.
  ///
  /// In zh, this message translates to:
  /// **'还没有可以观看的内容。'**
  String get emptyVideos;

  /// No description provided for @emptyFavorites.
  ///
  /// In zh, this message translates to:
  /// **'还没有收藏'**
  String get emptyFavorites;

  /// No description provided for @noServers.
  ///
  /// In zh, this message translates to:
  /// **'还没有媒体服务器'**
  String get noServers;

  /// No description provided for @noFileSources.
  ///
  /// In zh, this message translates to:
  /// **'还没有文件源'**
  String get noFileSources;

  /// No description provided for @emptyHere.
  ///
  /// In zh, this message translates to:
  /// **'这里没有可播放的条目'**
  String get emptyHere;

  /// No description provided for @noVideosInDir.
  ///
  /// In zh, this message translates to:
  /// **'此目录中没有视频文件'**
  String get noVideosInDir;

  /// No description provided for @fileGone.
  ///
  /// In zh, this message translates to:
  /// **'文件已不存在'**
  String get fileGone;

  /// No description provided for @searchInAllSources.
  ///
  /// In zh, this message translates to:
  /// **'在所有媒体源中搜索'**
  String get searchInAllSources;

  /// No description provided for @searchInServer.
  ///
  /// In zh, this message translates to:
  /// **'在此服务器中搜索'**
  String get searchInServer;

  /// No description provided for @searchInFolder.
  ///
  /// In zh, this message translates to:
  /// **'在此文件夹中搜索'**
  String get searchInFolder;

  /// No description provided for @browseByFolder.
  ///
  /// In zh, this message translates to:
  /// **'按目录浏览'**
  String get browseByFolder;

  /// No description provided for @viewAsGrid.
  ///
  /// In zh, this message translates to:
  /// **'以网格显示'**
  String get viewAsGrid;

  /// No description provided for @viewAsList.
  ///
  /// In zh, this message translates to:
  /// **'以列表显示'**
  String get viewAsList;

  /// No description provided for @playFromStart.
  ///
  /// In zh, this message translates to:
  /// **'从头播放'**
  String get playFromStart;

  /// No description provided for @markWatched.
  ///
  /// In zh, this message translates to:
  /// **'标记已看'**
  String get markWatched;

  /// No description provided for @markUnwatched.
  ///
  /// In zh, this message translates to:
  /// **'标记未看'**
  String get markUnwatched;

  /// No description provided for @addFavorite.
  ///
  /// In zh, this message translates to:
  /// **'添加收藏'**
  String get addFavorite;

  /// No description provided for @removeFavorite.
  ///
  /// In zh, this message translates to:
  /// **'取消收藏'**
  String get removeFavorite;

  /// No description provided for @moveToTop.
  ///
  /// In zh, this message translates to:
  /// **'移到开头'**
  String get moveToTop;

  /// No description provided for @removeFromList.
  ///
  /// In zh, this message translates to:
  /// **'从列表中移除'**
  String get removeFromList;

  /// No description provided for @rescan.
  ///
  /// In zh, this message translates to:
  /// **'重新扫描'**
  String get rescan;

  /// No description provided for @addFolder.
  ///
  /// In zh, this message translates to:
  /// **'添加目录'**
  String get addFolder;

  /// No description provided for @addFile.
  ///
  /// In zh, this message translates to:
  /// **'添加文件'**
  String get addFile;

  /// No description provided for @openFolder.
  ///
  /// In zh, this message translates to:
  /// **'打开目录'**
  String get openFolder;

  /// No description provided for @chooseFolder.
  ///
  /// In zh, this message translates to:
  /// **'选择目录'**
  String get chooseFolder;

  /// No description provided for @chooseFile.
  ///
  /// In zh, this message translates to:
  /// **'选择文件'**
  String get chooseFile;

  /// No description provided for @confirmDelete.
  ///
  /// In zh, this message translates to:
  /// **'确定要删除'**
  String get confirmDelete;

  /// No description provided for @fileRemovedFromDisk.
  ///
  /// In zh, this message translates to:
  /// **'文件会从磁盘上移除'**
  String get fileRemovedFromDisk;

  /// No description provided for @learningBarTitle.
  ///
  /// In zh, this message translates to:
  /// **'学习字幕'**
  String get learningBarTitle;

  /// No description provided for @playSpeed.
  ///
  /// In zh, this message translates to:
  /// **'播放速度'**
  String get playSpeed;

  /// No description provided for @rewind.
  ///
  /// In zh, this message translates to:
  /// **'快退'**
  String get rewind;

  /// No description provided for @fastForward.
  ///
  /// In zh, this message translates to:
  /// **'快进'**
  String get fastForward;

  /// No description provided for @mute.
  ///
  /// In zh, this message translates to:
  /// **'静音'**
  String get mute;

  /// No description provided for @unmute.
  ///
  /// In zh, this message translates to:
  /// **'取消静音'**
  String get unmute;

  /// No description provided for @fullscreen.
  ///
  /// In zh, this message translates to:
  /// **'全屏'**
  String get fullscreen;

  /// No description provided for @exitFullscreen.
  ///
  /// In zh, this message translates to:
  /// **'退出全屏'**
  String get exitFullscreen;

  /// No description provided for @playlist.
  ///
  /// In zh, this message translates to:
  /// **'播放列表'**
  String get playlist;

  /// No description provided for @skipIntro.
  ///
  /// In zh, this message translates to:
  /// **'跳过片头'**
  String get skipIntro;

  /// No description provided for @skipCredits.
  ///
  /// In zh, this message translates to:
  /// **'跳过片尾'**
  String get skipCredits;

  /// No description provided for @skipSegmentsTitle.
  ///
  /// In zh, this message translates to:
  /// **'跳过片头片尾'**
  String get skipSegmentsTitle;

  /// No description provided for @introSkipMode.
  ///
  /// In zh, this message translates to:
  /// **'跳过片头模式'**
  String get introSkipMode;

  /// No description provided for @creditsSkipMode.
  ///
  /// In zh, this message translates to:
  /// **'跳过片尾模式'**
  String get creditsSkipMode;

  /// No description provided for @skipModeOff.
  ///
  /// In zh, this message translates to:
  /// **'关闭'**
  String get skipModeOff;

  /// No description provided for @skipModeShowButton.
  ///
  /// In zh, this message translates to:
  /// **'显示按钮'**
  String get skipModeShowButton;

  /// No description provided for @skipModeAutoDetect.
  ///
  /// In zh, this message translates to:
  /// **'自动检测'**
  String get skipModeAutoDetect;

  /// No description provided for @skipModeAutoSkip.
  ///
  /// In zh, this message translates to:
  /// **'自动跳过'**
  String get skipModeAutoSkip;

  /// No description provided for @showNetworkSpeed.
  ///
  /// In zh, this message translates to:
  /// **'显示网速'**
  String get showNetworkSpeed;

  /// No description provided for @showNetworkSpeedHint.
  ///
  /// In zh, this message translates to:
  /// **'播放远端视频时，在信息栏显示当前网速'**
  String get showNetworkSpeedHint;

  /// No description provided for @revealInFileManager.
  ///
  /// In zh, this message translates to:
  /// **'在 Finder 中显示'**
  String get revealInFileManager;

  /// No description provided for @serverUnreachableAll.
  ///
  /// In zh, this message translates to:
  /// **'服务器的地址都连不上，请检查网络，或在高级选项中指定地址。'**
  String get serverUnreachableAll;

  /// No description provided for @addressFailoverHint.
  ///
  /// In zh, this message translates to:
  /// **'该地址连不上时会自动尝试其他地址。'**
  String get addressFailoverHint;

  /// No description provided for @advancedOptions.
  ///
  /// In zh, this message translates to:
  /// **'高级选项'**
  String get advancedOptions;

  /// No description provided for @preferredAddress.
  ///
  /// In zh, this message translates to:
  /// **'首选地址'**
  String get preferredAddress;

  /// No description provided for @manualInput.
  ///
  /// In zh, this message translates to:
  /// **'手动输入…'**
  String get manualInput;

  /// No description provided for @preferredAddressAuto.
  ///
  /// In zh, this message translates to:
  /// **'自动'**
  String get preferredAddressAuto;

  /// No description provided for @downloadAction.
  ///
  /// In zh, this message translates to:
  /// **'下载'**
  String get downloadAction;

  /// No description provided for @editAction.
  ///
  /// In zh, this message translates to:
  /// **'编辑'**
  String get editAction;

  /// No description provided for @fieldRequired.
  ///
  /// In zh, this message translates to:
  /// **'此项必填'**
  String get fieldRequired;

  /// No description provided for @invalidPort.
  ///
  /// In zh, this message translates to:
  /// **'端口必须是数字'**
  String get invalidPort;

  /// No description provided for @invalidAddress.
  ///
  /// In zh, this message translates to:
  /// **'地址格式不正确（示例：http://192.168.1.5:8096 或 host:port）'**
  String get invalidAddress;

  /// No description provided for @plexPinWaiting.
  ///
  /// In zh, this message translates to:
  /// **'等待授权…'**
  String get plexPinWaiting;

  /// No description provided for @plexPinDone.
  ///
  /// In zh, this message translates to:
  /// **'已登录 Plex'**
  String get plexPinDone;

  /// No description provided for @plexPinOpenPage.
  ///
  /// In zh, this message translates to:
  /// **'打开授权页'**
  String get plexPinOpenPage;

  /// No description provided for @cancelDownload.
  ///
  /// In zh, this message translates to:
  /// **'取消下载'**
  String get cancelDownload;

  /// No description provided for @installUpdate.
  ///
  /// In zh, this message translates to:
  /// **'安装更新'**
  String get installUpdate;

  /// No description provided for @installUpdateConfirm.
  ///
  /// In zh, this message translates to:
  /// **'安装更新会停止播放、保存进度并重启'**
  String get installUpdateConfirm;

  /// No description provided for @updateDownloadedAwaitingInstall.
  ///
  /// In zh, this message translates to:
  /// **'更新已下载，等待你确认安装'**
  String get updateDownloadedAwaitingInstall;

  /// No description provided for @downloadingUpdates.
  ///
  /// In zh, this message translates to:
  /// **'正在下载更新…'**
  String get downloadingUpdates;

  /// No description provided for @preparingUpdate.
  ///
  /// In zh, this message translates to:
  /// **'正在准备软件更新'**
  String get preparingUpdate;

  /// No description provided for @installingUpdate.
  ///
  /// In zh, this message translates to:
  /// **'正在安装更新…'**
  String get installingUpdate;

  /// No description provided for @verifyingUpdate.
  ///
  /// In zh, this message translates to:
  /// **'正在验证更新包…'**
  String get verifyingUpdate;

  /// No description provided for @updateIncompleteHint.
  ///
  /// In zh, this message translates to:
  /// **'更新未完成。请检查网络、可用空间或安装权限后重试；现有版本可以继续使用。'**
  String get updateIncompleteHint;

  /// No description provided for @downloadFailed.
  ///
  /// In zh, this message translates to:
  /// **'下载失败：'**
  String get downloadFailed;

  /// No description provided for @later.
  ///
  /// In zh, this message translates to:
  /// **'稍后'**
  String get later;

  /// No description provided for @showSkipIntroButton.
  ///
  /// In zh, this message translates to:
  /// **'显示跳过片头按钮'**
  String get showSkipIntroButton;

  /// No description provided for @subtitleList.
  ///
  /// In zh, this message translates to:
  /// **'字幕列表'**
  String get subtitleList;

  /// No description provided for @showSubtitleList.
  ///
  /// In zh, this message translates to:
  /// **'显示字幕列表'**
  String get showSubtitleList;

  /// No description provided for @hideSubtitleList.
  ///
  /// In zh, this message translates to:
  /// **'关闭字幕列表'**
  String get hideSubtitleList;

  /// No description provided for @previousSentence.
  ///
  /// In zh, this message translates to:
  /// **'上一句'**
  String get previousSentence;

  /// No description provided for @nextSentence.
  ///
  /// In zh, this message translates to:
  /// **'下一句'**
  String get nextSentence;

  /// No description provided for @addLocalSubtitle.
  ///
  /// In zh, this message translates to:
  /// **'添加本地字幕'**
  String get addLocalSubtitle;

  /// No description provided for @disableSubtitle.
  ///
  /// In zh, this message translates to:
  /// **'关闭字幕'**
  String get disableSubtitle;

  /// No description provided for @noSubtitles.
  ///
  /// In zh, this message translates to:
  /// **'没有找到字幕'**
  String get noSubtitles;

  /// No description provided for @audioTracks.
  ///
  /// In zh, this message translates to:
  /// **'音轨'**
  String get audioTracks;

  /// No description provided for @chapters.
  ///
  /// In zh, this message translates to:
  /// **'章节'**
  String get chapters;

  /// No description provided for @playbackMode.
  ///
  /// In zh, this message translates to:
  /// **'播放模式'**
  String get playbackMode;

  /// No description provided for @smallWindow.
  ///
  /// In zh, this message translates to:
  /// **'小窗模式'**
  String get smallWindow;

  /// No description provided for @playbackDetails.
  ///
  /// In zh, this message translates to:
  /// **'播放详情'**
  String get playbackDetails;

  /// No description provided for @playerKernel.
  ///
  /// In zh, this message translates to:
  /// **'播放器内核'**
  String get playerKernel;

  /// No description provided for @protocol.
  ///
  /// In zh, this message translates to:
  /// **'协议'**
  String get protocol;

  /// No description provided for @format.
  ///
  /// In zh, this message translates to:
  /// **'格式'**
  String get format;

  /// No description provided for @fileSize.
  ///
  /// In zh, this message translates to:
  /// **'大小'**
  String get fileSize;

  /// No description provided for @bitrate.
  ///
  /// In zh, this message translates to:
  /// **'码率'**
  String get bitrate;

  /// No description provided for @resolution.
  ///
  /// In zh, this message translates to:
  /// **'分辨率'**
  String get resolution;

  /// No description provided for @encoding.
  ///
  /// In zh, this message translates to:
  /// **'编码'**
  String get encoding;

  /// No description provided for @bitDepth.
  ///
  /// In zh, this message translates to:
  /// **'位深'**
  String get bitDepth;

  /// No description provided for @previousEpisode.
  ///
  /// In zh, this message translates to:
  /// **'上一集'**
  String get previousEpisode;

  /// No description provided for @nextEpisode.
  ///
  /// In zh, this message translates to:
  /// **'下一集'**
  String get nextEpisode;

  /// No description provided for @playerSubtitleStyle.
  ///
  /// In zh, this message translates to:
  /// **'字幕样式'**
  String get playerSubtitleStyle;

  /// No description provided for @playerSubtitleFontColor.
  ///
  /// In zh, this message translates to:
  /// **'字体颜色'**
  String get playerSubtitleFontColor;

  /// No description provided for @playerSubtitleBackground.
  ///
  /// In zh, this message translates to:
  /// **'背景颜色'**
  String get playerSubtitleBackground;

  /// No description provided for @playerSubtitleScale.
  ///
  /// In zh, this message translates to:
  /// **'字号'**
  String get playerSubtitleScale;

  /// No description provided for @playerSubtitlePosition.
  ///
  /// In zh, this message translates to:
  /// **'字幕位置'**
  String get playerSubtitlePosition;

  /// No description provided for @playerSubtitleAssOverride.
  ///
  /// In zh, this message translates to:
  /// **'原始字幕样式'**
  String get playerSubtitleAssOverride;

  /// No description provided for @playerSubtitleAssOverrideHint.
  ///
  /// In zh, this message translates to:
  /// **'使用字幕文件自带的样式，忽略上面的设置'**
  String get playerSubtitleAssOverrideHint;

  /// No description provided for @subtitleOffset.
  ///
  /// In zh, this message translates to:
  /// **'字幕偏移'**
  String get subtitleOffset;

  /// No description provided for @loadingSubtitle.
  ///
  /// In zh, this message translates to:
  /// **'正在载入字幕'**
  String get loadingSubtitle;

  /// No description provided for @noChapters.
  ///
  /// In zh, this message translates to:
  /// **'这个视频没有章节'**
  String get noChapters;

  /// No description provided for @playerFitWindow.
  ///
  /// In zh, this message translates to:
  /// **'播放器大小自适应'**
  String get playerFitWindow;

  /// No description provided for @videoFillWindow.
  ///
  /// In zh, this message translates to:
  /// **'视频完全铺满窗口'**
  String get videoFillWindow;

  /// No description provided for @videoFit.
  ///
  /// In zh, this message translates to:
  /// **'画面比例'**
  String get videoFit;

  /// No description provided for @videoFitContain.
  ///
  /// In zh, this message translates to:
  /// **'适应'**
  String get videoFitContain;

  /// No description provided for @videoFitCover.
  ///
  /// In zh, this message translates to:
  /// **'填满'**
  String get videoFitCover;

  /// No description provided for @videoFitStretch.
  ///
  /// In zh, this message translates to:
  /// **'拉伸'**
  String get videoFitStretch;

  /// No description provided for @danmakuOffsetTitle.
  ///
  /// In zh, this message translates to:
  /// **'时间偏移'**
  String get danmakuOffsetTitle;

  /// No description provided for @danmakuEdit.
  ///
  /// In zh, this message translates to:
  /// **'编辑弹幕'**
  String get danmakuEdit;

  /// No description provided for @danmakuDelete.
  ///
  /// In zh, this message translates to:
  /// **'删除弹幕'**
  String get danmakuDelete;

  /// No description provided for @danmakuNotConfigured.
  ///
  /// In zh, this message translates to:
  /// **'还没有配置弹幕'**
  String get danmakuNotConfigured;

  /// No description provided for @danmakuApiList.
  ///
  /// In zh, this message translates to:
  /// **'弹幕接口'**
  String get danmakuApiList;

  /// No description provided for @danmakuApiHint.
  ///
  /// In zh, this message translates to:
  /// **'支持兼容弹弹Play协议的API'**
  String get danmakuApiHint;

  /// No description provided for @danmakuApiUrl.
  ///
  /// In zh, this message translates to:
  /// **'接口地址'**
  String get danmakuApiUrl;

  /// No description provided for @danmakuApiName.
  ///
  /// In zh, this message translates to:
  /// **'名称'**
  String get danmakuApiName;

  /// No description provided for @danmakuApiTest.
  ///
  /// In zh, this message translates to:
  /// **'测试连接'**
  String get danmakuApiTest;

  /// No description provided for @danmakuApiTestOk.
  ///
  /// In zh, this message translates to:
  /// **'连接成功'**
  String get danmakuApiTestOk;

  /// No description provided for @danmakuApiTestFailed.
  ///
  /// In zh, this message translates to:
  /// **'连接失败：'**
  String get danmakuApiTestFailed;

  /// No description provided for @danmakuNoApi.
  ///
  /// In zh, this message translates to:
  /// **'还没有弹幕接口'**
  String get danmakuNoApi;

  /// No description provided for @danmakuSearchSeason.
  ///
  /// In zh, this message translates to:
  /// **'季'**
  String get danmakuSearchSeason;

  /// No description provided for @danmakuSearchEpisode.
  ///
  /// In zh, this message translates to:
  /// **'集'**
  String get danmakuSearchEpisode;

  /// No description provided for @danmakuSearchAnime.
  ///
  /// In zh, this message translates to:
  /// **'作品'**
  String get danmakuSearchAnime;

  /// No description provided for @danmakuSelectFailed.
  ///
  /// In zh, this message translates to:
  /// **'弹幕选择失败'**
  String get danmakuSelectFailed;

  /// No description provided for @lockControls.
  ///
  /// In zh, this message translates to:
  /// **'锁定控制'**
  String get lockControls;

  /// No description provided for @unlockControls.
  ///
  /// In zh, this message translates to:
  /// **'解除锁定'**
  String get unlockControls;

  /// No description provided for @volumeBoost.
  ///
  /// In zh, this message translates to:
  /// **'音量增强'**
  String get volumeBoost;

  /// No description provided for @progressPreview.
  ///
  /// In zh, this message translates to:
  /// **'进度条预览'**
  String get progressPreview;

  /// No description provided for @showControlsOnMove.
  ///
  /// In zh, this message translates to:
  /// **'关闭后鼠标移动就会显示所有控件'**
  String get showControlsOnMove;

  /// No description provided for @resumeOnMouseLeave.
  ///
  /// In zh, this message translates to:
  /// **'鼠标离开时恢复播放'**
  String get resumeOnMouseLeave;

  /// No description provided for @videoRange.
  ///
  /// In zh, this message translates to:
  /// **'视频范围'**
  String get videoRange;

  /// No description provided for @codec.
  ///
  /// In zh, this message translates to:
  /// **'编解码器'**
  String get codec;

  /// No description provided for @cannotSeek.
  ///
  /// In zh, this message translates to:
  /// **'不支持拖动进度'**
  String get cannotSeek;

  /// No description provided for @unexpectedPlayerError.
  ///
  /// In zh, this message translates to:
  /// **'播放器遇到意外错误，播放已停止。'**
  String get unexpectedPlayerError;

  /// No description provided for @translateSelection.
  ///
  /// In zh, this message translates to:
  /// **'翻译选中的文字'**
  String get translateSelection;

  /// No description provided for @speakSelection.
  ///
  /// In zh, this message translates to:
  /// **'朗读选中的文字'**
  String get speakSelection;

  /// No description provided for @playPronunciation.
  ///
  /// In zh, this message translates to:
  /// **'播放发音'**
  String get playPronunciation;

  /// No description provided for @learningEnglishOnly.
  ///
  /// In zh, this message translates to:
  /// **'学习语言目前仅支持英文'**
  String get learningEnglishOnly;

  /// No description provided for @queryDictAndPause.
  ///
  /// In zh, this message translates to:
  /// **'查询词典并暂停视频'**
  String get queryDictAndPause;

  /// No description provided for @translationLanguage.
  ///
  /// In zh, this message translates to:
  /// **'翻译语言'**
  String get translationLanguage;

  /// No description provided for @subtitleStyle.
  ///
  /// In zh, this message translates to:
  /// **'字幕样式'**
  String get subtitleStyle;

  /// No description provided for @opacity.
  ///
  /// In zh, this message translates to:
  /// **'不透明度'**
  String get opacity;

  /// No description provided for @searchSubtitle.
  ///
  /// In zh, this message translates to:
  /// **'搜索字幕'**
  String get searchSubtitle;

  /// No description provided for @subtitlePreview.
  ///
  /// In zh, this message translates to:
  /// **'这是译文字幕效果预览'**
  String get subtitlePreview;

  /// No description provided for @dictionary.
  ///
  /// In zh, this message translates to:
  /// **'词典'**
  String get dictionary;

  /// No description provided for @readAloudOriginal.
  ///
  /// In zh, this message translates to:
  /// **'朗读选中的文字'**
  String get readAloudOriginal;

  /// No description provided for @readAloudTranslation.
  ///
  /// In zh, this message translates to:
  /// **'朗读译文'**
  String get readAloudTranslation;

  /// No description provided for @translating.
  ///
  /// In zh, this message translates to:
  /// **'翻译中…'**
  String get translating;

  /// No description provided for @translateFailed.
  ///
  /// In zh, this message translates to:
  /// **'翻译失败，请检查网络后重试。'**
  String get translateFailed;

  /// No description provided for @dictLookupFailed.
  ///
  /// In zh, this message translates to:
  /// **'词典查询失败，请检查网络后重试。'**
  String get dictLookupFailed;

  /// No description provided for @noDictionaryResult.
  ///
  /// In zh, this message translates to:
  /// **'没有找到词典结果'**
  String get noDictionaryResult;

  /// No description provided for @lookingUp.
  ///
  /// In zh, this message translates to:
  /// **'查询中…'**
  String get lookingUp;

  /// No description provided for @followSystem.
  ///
  /// In zh, this message translates to:
  /// **'跟随系统'**
  String get followSystem;

  /// No description provided for @zhCN.
  ///
  /// In zh, this message translates to:
  /// **'简体中文'**
  String get zhCN;

  /// No description provided for @imageCache.
  ///
  /// In zh, this message translates to:
  /// **'图片缓存'**
  String get imageCache;

  /// No description provided for @clearImageCache.
  ///
  /// In zh, this message translates to:
  /// **'清除图片缓存'**
  String get clearImageCache;

  /// No description provided for @imageCacheCleared.
  ///
  /// In zh, this message translates to:
  /// **'图片缓存已清除'**
  String get imageCacheCleared;

  /// No description provided for @postersRedownload.
  ///
  /// In zh, this message translates to:
  /// **'海报和剧照会在下次浏览时重新下载'**
  String get postersRedownload;

  /// No description provided for @checkUpdates.
  ///
  /// In zh, this message translates to:
  /// **'检查更新'**
  String get checkUpdates;

  /// No description provided for @autoCheckUpdates.
  ///
  /// In zh, this message translates to:
  /// **'自动检查更新'**
  String get autoCheckUpdates;

  /// No description provided for @autoDownloadUpdates.
  ///
  /// In zh, this message translates to:
  /// **'自动下载更新'**
  String get autoDownloadUpdates;

  /// No description provided for @currentVersion.
  ///
  /// In zh, this message translates to:
  /// **'当前版本'**
  String get currentVersion;

  /// No description provided for @lastCheck.
  ///
  /// In zh, this message translates to:
  /// **'上次检查'**
  String get lastCheck;

  /// No description provided for @upToDate.
  ///
  /// In zh, this message translates to:
  /// **'当前已是最新版本'**
  String get upToDate;

  /// No description provided for @updateAvailable.
  ///
  /// In zh, this message translates to:
  /// **'有可用更新'**
  String get updateAvailable;

  /// No description provided for @skipThisVersion.
  ///
  /// In zh, this message translates to:
  /// **'跳过此版本'**
  String get skipThisVersion;

  /// No description provided for @remindLater.
  ///
  /// In zh, this message translates to:
  /// **'稍后提醒'**
  String get remindLater;

  /// No description provided for @checkingUpdates.
  ///
  /// In zh, this message translates to:
  /// **'正在检查更新'**
  String get checkingUpdates;

  /// No description provided for @checkingUpdatesEllipsis.
  ///
  /// In zh, this message translates to:
  /// **'正在检查更新…'**
  String get checkingUpdatesEllipsis;

  /// No description provided for @latestVersion.
  ///
  /// In zh, this message translates to:
  /// **'最新版本'**
  String get latestVersion;

  /// No description provided for @noReleaseNotes.
  ///
  /// In zh, this message translates to:
  /// **'此版本没有更新说明。'**
  String get noReleaseNotes;

  /// No description provided for @sendAnonymousUsage.
  ///
  /// In zh, this message translates to:
  /// **'发送匿名使用数据'**
  String get sendAnonymousUsage;

  /// No description provided for @anonymousExplain.
  ///
  /// In zh, this message translates to:
  /// **'数据以匿名形式收集,无法用于识别您的个人身份'**
  String get anonymousExplain;

  /// No description provided for @openSourceLicenses.
  ///
  /// In zh, this message translates to:
  /// **'开源许可'**
  String get openSourceLicenses;

  /// No description provided for @thirdPartyComponents.
  ///
  /// In zh, this message translates to:
  /// **'第三方开源组件'**
  String get thirdPartyComponents;

  /// No description provided for @feedback.
  ///
  /// In zh, this message translates to:
  /// **'问题反馈'**
  String get feedback;

  /// No description provided for @cannotOpenLogDir.
  ///
  /// In zh, this message translates to:
  /// **'无法打开日志目录'**
  String get cannotOpenLogDir;

  /// No description provided for @moreSettings.
  ///
  /// In zh, this message translates to:
  /// **'更多设置'**
  String get moreSettings;

  /// No description provided for @serverAddress.
  ///
  /// In zh, this message translates to:
  /// **'服务器地址'**
  String get serverAddress;

  /// No description provided for @duplicateSource.
  ///
  /// In zh, this message translates to:
  /// **'媒体源不能重复'**
  String get duplicateSource;

  /// No description provided for @cannotConnectSource.
  ///
  /// In zh, this message translates to:
  /// **'无法连接媒体源'**
  String get cannotConnectSource;

  /// No description provided for @sourceUnavailable.
  ///
  /// In zh, this message translates to:
  /// **'这个文件源已不可用'**
  String get sourceUnavailable;

  /// No description provided for @serverUnavailable.
  ///
  /// In zh, this message translates to:
  /// **'这个媒体服务器已不可用'**
  String get serverUnavailable;

  /// No description provided for @sourceNoVideos.
  ///
  /// In zh, this message translates to:
  /// **'这个源里还没有扫描到视频文件'**
  String get sourceNoVideos;

  /// No description provided for @serverNoFavorites.
  ///
  /// In zh, this message translates to:
  /// **'此服务器上还没有收藏'**
  String get serverNoFavorites;

  /// No description provided for @expandServers.
  ///
  /// In zh, this message translates to:
  /// **'展开服务器'**
  String get expandServers;

  /// No description provided for @collapseServers.
  ///
  /// In zh, this message translates to:
  /// **'收起服务器'**
  String get collapseServers;

  /// No description provided for @expandFiles.
  ///
  /// In zh, this message translates to:
  /// **'展开文件'**
  String get expandFiles;

  /// No description provided for @collapseFiles.
  ///
  /// In zh, this message translates to:
  /// **'收起文件'**
  String get collapseFiles;

  /// No description provided for @settingsGeneral.
  ///
  /// In zh, this message translates to:
  /// **'通用'**
  String get settingsGeneral;

  /// No description provided for @settingsPlay.
  ///
  /// In zh, this message translates to:
  /// **'播放'**
  String get settingsPlay;

  /// No description provided for @settingsExtensions.
  ///
  /// In zh, this message translates to:
  /// **'扩展'**
  String get settingsExtensions;

  /// No description provided for @settingsAbout.
  ///
  /// In zh, this message translates to:
  /// **'关于'**
  String get settingsAbout;

  /// No description provided for @appearance.
  ///
  /// In zh, this message translates to:
  /// **'外观'**
  String get appearance;

  /// No description provided for @theme.
  ///
  /// In zh, this message translates to:
  /// **'主题'**
  String get theme;

  /// No description provided for @themeLight.
  ///
  /// In zh, this message translates to:
  /// **'亮色'**
  String get themeLight;

  /// No description provided for @themeDark.
  ///
  /// In zh, this message translates to:
  /// **'暗色'**
  String get themeDark;

  /// No description provided for @accentColor.
  ///
  /// In zh, this message translates to:
  /// **'强调色'**
  String get accentColor;

  /// No description provided for @accentBlue.
  ///
  /// In zh, this message translates to:
  /// **'蓝色'**
  String get accentBlue;

  /// No description provided for @accentPurple.
  ///
  /// In zh, this message translates to:
  /// **'紫色'**
  String get accentPurple;

  /// No description provided for @accentPink.
  ///
  /// In zh, this message translates to:
  /// **'粉色'**
  String get accentPink;

  /// No description provided for @accentRed.
  ///
  /// In zh, this message translates to:
  /// **'红色'**
  String get accentRed;

  /// No description provided for @accentOrange.
  ///
  /// In zh, this message translates to:
  /// **'橙色'**
  String get accentOrange;

  /// No description provided for @accentGreen.
  ///
  /// In zh, this message translates to:
  /// **'绿色'**
  String get accentGreen;

  /// No description provided for @language.
  ///
  /// In zh, this message translates to:
  /// **'语言'**
  String get language;

  /// No description provided for @languageEnglish.
  ///
  /// In zh, this message translates to:
  /// **'English'**
  String get languageEnglish;

  /// No description provided for @languageChinese.
  ///
  /// In zh, this message translates to:
  /// **'简体中文'**
  String get languageChinese;

  /// No description provided for @storage.
  ///
  /// In zh, this message translates to:
  /// **'存储'**
  String get storage;

  /// No description provided for @used.
  ///
  /// In zh, this message translates to:
  /// **'已占用'**
  String get used;

  /// No description provided for @clearCache.
  ///
  /// In zh, this message translates to:
  /// **'清除缓存'**
  String get clearCache;

  /// No description provided for @logs.
  ///
  /// In zh, this message translates to:
  /// **'日志'**
  String get logs;

  /// No description provided for @openDirectory.
  ///
  /// In zh, this message translates to:
  /// **'打开目录'**
  String get openDirectory;

  /// No description provided for @logDirUnavailable.
  ///
  /// In zh, this message translates to:
  /// **'无法打开日志目录：'**
  String get logDirUnavailable;

  /// No description provided for @playerSection.
  ///
  /// In zh, this message translates to:
  /// **'播放器'**
  String get playerSection;

  /// No description provided for @skipIntroHint.
  ///
  /// In zh, this message translates to:
  /// **'显示跳过片头按钮。需要服务器已提供片头信息；Jellyfin 依赖 Intro Skipper 插件。'**
  String get skipIntroHint;

  /// No description provided for @progressPreviewHint.
  ///
  /// In zh, this message translates to:
  /// **'鼠标在进度条上悬浮时显示对应时间点的缩略图'**
  String get progressPreviewHint;

  /// No description provided for @edgeControls.
  ///
  /// In zh, this message translates to:
  /// **'仅在鼠标移动到边缘时显示播放器控件'**
  String get edgeControls;

  /// No description provided for @edgeControlsHint.
  ///
  /// In zh, this message translates to:
  /// **'当鼠标移动到播放器底部时显示控制栏，移动到顶部时显示信息栏；关闭后鼠标移动就会显示所有控件'**
  String get edgeControlsHint;

  /// No description provided for @playerFitWindowHint.
  ///
  /// In zh, this message translates to:
  /// **'播放器和视频的长宽比相同，视频完全铺满窗口；关闭后播放器保持默认的窗口大小。'**
  String get playerFitWindowHint;

  /// No description provided for @subtitles.
  ///
  /// In zh, this message translates to:
  /// **'字幕'**
  String get subtitles;

  /// No description provided for @preferredSubtitleLanguage.
  ///
  /// In zh, this message translates to:
  /// **'字幕偏好语言'**
  String get preferredSubtitleLanguage;

  /// No description provided for @preferredSubtitleHint.
  ///
  /// In zh, this message translates to:
  /// **'未手动选择字幕时，根据偏好语言自动选择字幕'**
  String get preferredSubtitleHint;

  /// No description provided for @subtitleAuto.
  ///
  /// In zh, this message translates to:
  /// **'自动'**
  String get subtitleAuto;

  /// No description provided for @subtitleChineseTraditional.
  ///
  /// In zh, this message translates to:
  /// **'中文（繁體）'**
  String get subtitleChineseTraditional;

  /// No description provided for @subtitleJapanese.
  ///
  /// In zh, this message translates to:
  /// **'日本語'**
  String get subtitleJapanese;

  /// No description provided for @subtitleKorean.
  ///
  /// In zh, this message translates to:
  /// **'한국어'**
  String get subtitleKorean;

  /// No description provided for @learningSection.
  ///
  /// In zh, this message translates to:
  /// **'学习模式'**
  String get learningSection;

  /// No description provided for @enable.
  ///
  /// In zh, this message translates to:
  /// **'启用'**
  String get enable;

  /// No description provided for @hoverLookup.
  ///
  /// In zh, this message translates to:
  /// **'鼠标悬停查词'**
  String get hoverLookup;

  /// No description provided for @hoverLookupHint.
  ///
  /// In zh, this message translates to:
  /// **'当鼠标在单词上悬停时，查询词典并暂停视频，鼠标离开时恢复播放'**
  String get hoverLookupHint;

  /// No description provided for @sentenceNavigation.
  ///
  /// In zh, this message translates to:
  /// **'句子导航'**
  String get sentenceNavigation;

  /// No description provided for @sentenceNavigationHint.
  ///
  /// In zh, this message translates to:
  /// **'视频控制栏中增加上一句和下一句按钮'**
  String get sentenceNavigationHint;

  /// No description provided for @subtitleListHint.
  ///
  /// In zh, this message translates to:
  /// **'在播放器的右侧显示字幕列表'**
  String get subtitleListHint;

  /// No description provided for @resetDefaults.
  ///
  /// In zh, this message translates to:
  /// **'恢复默认'**
  String get resetDefaults;

  /// No description provided for @subtitlePreviewOriginal.
  ///
  /// In zh, this message translates to:
  /// **'This is the original subtitle line'**
  String get subtitlePreviewOriginal;

  /// No description provided for @subtitleOriginal.
  ///
  /// In zh, this message translates to:
  /// **'原文'**
  String get subtitleOriginal;

  /// No description provided for @subtitleTranslation.
  ///
  /// In zh, this message translates to:
  /// **'译文'**
  String get subtitleTranslation;

  /// No description provided for @color.
  ///
  /// In zh, this message translates to:
  /// **'颜色'**
  String get color;

  /// No description provided for @fontSize.
  ///
  /// In zh, this message translates to:
  /// **'字号'**
  String get fontSize;

  /// No description provided for @fontWeight.
  ///
  /// In zh, this message translates to:
  /// **'字重'**
  String get fontWeight;

  /// No description provided for @background.
  ///
  /// In zh, this message translates to:
  /// **'背景'**
  String get background;

  /// No description provided for @backgroundHint.
  ///
  /// In zh, this message translates to:
  /// **'字幕框的颜色和不透明度'**
  String get backgroundHint;

  /// No description provided for @seasons.
  ///
  /// In zh, this message translates to:
  /// **'季'**
  String get seasons;

  /// No description provided for @episodesLabel.
  ///
  /// In zh, this message translates to:
  /// **'剧集'**
  String get episodesLabel;

  /// No description provided for @noEpisodes.
  ///
  /// In zh, this message translates to:
  /// **'这部剧集还没有可播放的剧集。'**
  String get noEpisodes;

  /// No description provided for @episodeLoadFailed.
  ///
  /// In zh, this message translates to:
  /// **'剧集加载失败，请检查网络后重试。'**
  String get episodeLoadFailed;

  /// No description provided for @overviewSection.
  ///
  /// In zh, this message translates to:
  /// **'简介'**
  String get overviewSection;

  /// No description provided for @castSection.
  ///
  /// In zh, this message translates to:
  /// **'演员'**
  String get castSection;

  /// No description provided for @similarSection.
  ///
  /// In zh, this message translates to:
  /// **'更多类似'**
  String get similarSection;

  /// No description provided for @resumePlayback.
  ///
  /// In zh, this message translates to:
  /// **'恢复播放'**
  String get resumePlayback;

  /// No description provided for @directorLabel.
  ///
  /// In zh, this message translates to:
  /// **'导演'**
  String get directorLabel;

  /// No description provided for @writerLabel.
  ///
  /// In zh, this message translates to:
  /// **'编剧'**
  String get writerLabel;

  /// No description provided for @producerLabel.
  ///
  /// In zh, this message translates to:
  /// **'制片'**
  String get producerLabel;

  /// No description provided for @guestActorLabel.
  ///
  /// In zh, this message translates to:
  /// **'客串演员'**
  String get guestActorLabel;

  /// No description provided for @actorLabel.
  ///
  /// In zh, this message translates to:
  /// **'演员'**
  String get actorLabel;

  /// No description provided for @noCast.
  ///
  /// In zh, this message translates to:
  /// **'暂无演职人员。'**
  String get noCast;

  /// No description provided for @noSimilar.
  ///
  /// In zh, this message translates to:
  /// **'暂无更多类似的标题。'**
  String get noSimilar;

  /// No description provided for @detailLoadFailed.
  ///
  /// In zh, this message translates to:
  /// **'详情加载失败，请检查网络后重试。'**
  String get detailLoadFailed;

  /// No description provided for @noPersonItems.
  ///
  /// In zh, this message translates to:
  /// **'这里没有可播放的条目。'**
  String get noPersonItems;

  /// No description provided for @softwareUpdate.
  ///
  /// In zh, this message translates to:
  /// **'软件更新'**
  String get softwareUpdate;

  /// No description provided for @neverChecked.
  ///
  /// In zh, this message translates to:
  /// **'尚未检查更新'**
  String get neverChecked;

  /// No description provided for @updateCheckFailed.
  ///
  /// In zh, this message translates to:
  /// **'查询失败，请检查网络后重试。'**
  String get updateCheckFailed;

  /// No description provided for @support.
  ///
  /// In zh, this message translates to:
  /// **'支持'**
  String get support;

  /// No description provided for @telegram.
  ///
  /// In zh, this message translates to:
  /// **'Telegram'**
  String get telegram;

  /// No description provided for @github.
  ///
  /// In zh, this message translates to:
  /// **'GitHub'**
  String get github;

  /// No description provided for @website.
  ///
  /// In zh, this message translates to:
  /// **'官网'**
  String get website;

  /// No description provided for @view.
  ///
  /// In zh, this message translates to:
  /// **'查看'**
  String get view;

  /// No description provided for @cannotOpenBrowser.
  ///
  /// In zh, this message translates to:
  /// **'无法打开浏览器，请手动访问'**
  String get cannotOpenBrowser;

  /// No description provided for @supportTelegramUrl.
  ///
  /// In zh, this message translates to:
  /// **'https://t.me/+71lcg5GEq0w5MDhh'**
  String get supportTelegramUrl;

  /// No description provided for @supportGithubUrl.
  ///
  /// In zh, this message translates to:
  /// **'https://github.com/liimyauk/lexinema'**
  String get supportGithubUrl;

  /// No description provided for @supportIssuesUrl.
  ///
  /// In zh, this message translates to:
  /// **'https://github.com/liimyauk/lexinema/issues'**
  String get supportIssuesUrl;

  /// No description provided for @supportWebsiteUrl.
  ///
  /// In zh, this message translates to:
  /// **'https://github.com/liimyauk/lexinema'**
  String get supportWebsiteUrl;

  /// No description provided for @privacySection.
  ///
  /// In zh, this message translates to:
  /// **'隐私'**
  String get privacySection;

  /// No description provided for @privacyExplain.
  ///
  /// In zh, this message translates to:
  /// **'收集非敏感的使用数据来帮助改善 Lexinema。数据以匿名形式收集，无法用于识别您的个人身份。'**
  String get privacyExplain;

  /// No description provided for @manageServers.
  ///
  /// In zh, this message translates to:
  /// **'管理服务器'**
  String get manageServers;

  /// No description provided for @emptyFavoritesContent.
  ///
  /// In zh, this message translates to:
  /// **'还没有收藏的内容。'**
  String get emptyFavoritesContent;

  /// No description provided for @openFailed.
  ///
  /// In zh, this message translates to:
  /// **'打开失败: {error}'**
  String openFailed(String error);

  /// No description provided for @fileSources.
  ///
  /// In zh, this message translates to:
  /// **'文件源'**
  String get fileSources;

  /// No description provided for @scanLocalFolder.
  ///
  /// In zh, this message translates to:
  /// **'扫描本地文件夹入库'**
  String get scanLocalFolder;

  /// No description provided for @scannedVideos.
  ///
  /// In zh, this message translates to:
  /// **'已入库 {count} 个视频'**
  String scannedVideos(String count);

  /// No description provided for @flatAllFiles.
  ///
  /// In zh, this message translates to:
  /// **'（平铺：全部文件）'**
  String get flatAllFiles;

  /// No description provided for @embyBrowseHint.
  ///
  /// In zh, this message translates to:
  /// **'Emby/Jellyfin 源请在「媒体库-扫描」或即将到来的服务器库视图中浏览'**
  String get embyBrowseHint;

  /// No description provided for @viewMenu.
  ///
  /// In zh, this message translates to:
  /// **'视图'**
  String get viewMenu;

  /// No description provided for @flatRecursive.
  ///
  /// In zh, this message translates to:
  /// **'平铺（递归全部文件）'**
  String get flatRecursive;

  /// No description provided for @layoutWith.
  ///
  /// In zh, this message translates to:
  /// **'布局：{layout}'**
  String layoutWith(String layout);

  /// No description provided for @layoutGrid.
  ///
  /// In zh, this message translates to:
  /// **'网格'**
  String get layoutGrid;

  /// No description provided for @layoutList.
  ///
  /// In zh, this message translates to:
  /// **'列表'**
  String get layoutList;

  /// No description provided for @toggleGridList.
  ///
  /// In zh, this message translates to:
  /// **'切换 网格/列表'**
  String get toggleGridList;

  /// No description provided for @sortByName.
  ///
  /// In zh, this message translates to:
  /// **'按名称'**
  String get sortByName;

  /// No description provided for @sortBySize.
  ///
  /// In zh, this message translates to:
  /// **'按大小'**
  String get sortBySize;

  /// No description provided for @sortByDate.
  ///
  /// In zh, this message translates to:
  /// **'按日期'**
  String get sortByDate;

  /// No description provided for @sortDescending.
  ///
  /// In zh, this message translates to:
  /// **'降序 ↑'**
  String get sortDescending;

  /// No description provided for @sortAscending.
  ///
  /// In zh, this message translates to:
  /// **'升序 ↓'**
  String get sortAscending;

  /// No description provided for @back.
  ///
  /// In zh, this message translates to:
  /// **'返回'**
  String get back;

  /// No description provided for @retry.
  ///
  /// In zh, this message translates to:
  /// **'重试'**
  String get retry;

  /// No description provided for @play.
  ///
  /// In zh, this message translates to:
  /// **'播放'**
  String get play;

  /// No description provided for @favoriteAction.
  ///
  /// In zh, this message translates to:
  /// **'收藏'**
  String get favoriteAction;

  /// No description provided for @unfavoriteAction.
  ///
  /// In zh, this message translates to:
  /// **'取消收藏'**
  String get unfavoriteAction;

  /// No description provided for @unwatchedAction.
  ///
  /// In zh, this message translates to:
  /// **'取消已看'**
  String get unwatchedAction;

  /// No description provided for @hoursDuration.
  ///
  /// In zh, this message translates to:
  /// **'{hours} 小时'**
  String hoursDuration(String hours);

  /// No description provided for @hoursMinutesDuration.
  ///
  /// In zh, this message translates to:
  /// **'{hours} 小时 {minutes} 分钟'**
  String hoursMinutesDuration(String hours, String minutes);

  /// No description provided for @minutesDuration.
  ///
  /// In zh, this message translates to:
  /// **'{minutes} 分钟'**
  String minutesDuration(String minutes);

  /// No description provided for @seasonTitle.
  ///
  /// In zh, this message translates to:
  /// **'第 {season} 季'**
  String seasonTitle(String season);

  /// No description provided for @episodesCount.
  ///
  /// In zh, this message translates to:
  /// **'剧集 {count}'**
  String episodesCount(String count);

  /// No description provided for @vocabBook.
  ///
  /// In zh, this message translates to:
  /// **'生词本'**
  String get vocabBook;

  /// No description provided for @noAudioTracks.
  ///
  /// In zh, this message translates to:
  /// **'没有找到音轨'**
  String get noAudioTracks;

  /// No description provided for @emptyQueue.
  ///
  /// In zh, this message translates to:
  /// **'空'**
  String get emptyQueue;

  /// No description provided for @close.
  ///
  /// In zh, this message translates to:
  /// **'关闭'**
  String get close;

  /// No description provided for @alreadyInVocab.
  ///
  /// In zh, this message translates to:
  /// **'已在生词本'**
  String get alreadyInVocab;

  /// No description provided for @addToVocab.
  ///
  /// In zh, this message translates to:
  /// **'加入生词本'**
  String get addToVocab;

  /// No description provided for @audioTrackN.
  ///
  /// In zh, this message translates to:
  /// **'音轨 {index}'**
  String audioTrackN(String index);

  /// No description provided for @subtitleTrackN.
  ///
  /// In zh, this message translates to:
  /// **'字幕 {index}'**
  String subtitleTrackN(String index);

  /// No description provided for @chapterN.
  ///
  /// In zh, this message translates to:
  /// **'章节 {index}'**
  String chapterN(String index);

  /// No description provided for @playlistWithCount.
  ///
  /// In zh, this message translates to:
  /// **'播放列表({count})'**
  String playlistWithCount(String count);

  /// No description provided for @cannotConnectSourceHint.
  ///
  /// In zh, this message translates to:
  /// **'无法连接到该媒体源，请检查地址和网络。'**
  String get cannotConnectSourceHint;

  /// No description provided for @relogin.
  ///
  /// In zh, this message translates to:
  /// **'重新登录'**
  String get relogin;

  /// No description provided for @refresh.
  ///
  /// In zh, this message translates to:
  /// **'刷新'**
  String get refresh;

  /// No description provided for @libraryTab.
  ///
  /// In zh, this message translates to:
  /// **'媒体库'**
  String get libraryTab;

  /// No description provided for @noMatches.
  ///
  /// In zh, this message translates to:
  /// **'此服务器中没有匹配的标题。'**
  String get noMatches;

  /// No description provided for @emptyLibraryFilter.
  ///
  /// In zh, this message translates to:
  /// **'这个媒体库里没有符合条件的内容。'**
  String get emptyLibraryFilter;

  /// No description provided for @addSourceDialog.
  ///
  /// In zh, this message translates to:
  /// **'添加媒体源'**
  String get addSourceDialog;

  /// No description provided for @signedInTo.
  ///
  /// In zh, this message translates to:
  /// **'已登录 {name}'**
  String signedInTo(String name);

  /// No description provided for @noSourcesHint.
  ///
  /// In zh, this message translates to:
  /// **'还没有媒体源,点 + 添加'**
  String get noSourcesHint;

  /// No description provided for @signIn.
  ///
  /// In zh, this message translates to:
  /// **'登录'**
  String get signIn;

  /// No description provided for @signedOut.
  ///
  /// In zh, this message translates to:
  /// **'已退出登录'**
  String get signedOut;

  /// No description provided for @signOut.
  ///
  /// In zh, this message translates to:
  /// **'退出登录'**
  String get signOut;

  /// No description provided for @addSourceKind.
  ///
  /// In zh, this message translates to:
  /// **'添加{kind}源'**
  String addSourceKind(String kind);

  /// No description provided for @displayName.
  ///
  /// In zh, this message translates to:
  /// **'显示名称'**
  String get displayName;

  /// No description provided for @hostField.
  ///
  /// In zh, this message translates to:
  /// **'主机 (host)'**
  String get hostField;

  /// No description provided for @rootPath.
  ///
  /// In zh, this message translates to:
  /// **'根目录路径'**
  String get rootPath;

  /// No description provided for @shareName.
  ///
  /// In zh, this message translates to:
  /// **'共享名'**
  String get shareName;

  /// No description provided for @exportPath.
  ///
  /// In zh, this message translates to:
  /// **'导出路径'**
  String get exportPath;

  /// No description provided for @portField.
  ///
  /// In zh, this message translates to:
  /// **'端口'**
  String get portField;

  /// No description provided for @usernameOptional.
  ///
  /// In zh, this message translates to:
  /// **'用户名(可空)'**
  String get usernameOptional;

  /// No description provided for @plexTokenField.
  ///
  /// In zh, this message translates to:
  /// **'Plex Token(可空,可在设置里登录)'**
  String get plexTokenField;

  /// No description provided for @passwordOptional.
  ///
  /// In zh, this message translates to:
  /// **'密码(可空)'**
  String get passwordOptional;

  /// No description provided for @cancel.
  ///
  /// In zh, this message translates to:
  /// **'取消'**
  String get cancel;

  /// No description provided for @save.
  ///
  /// In zh, this message translates to:
  /// **'保存'**
  String get save;

  /// No description provided for @vocabTitle.
  ///
  /// In zh, this message translates to:
  /// **'生词本({count})'**
  String vocabTitle(String count);

  /// No description provided for @vocabEmptyHint.
  ///
  /// In zh, this message translates to:
  /// **'播放器里点字幕单词即可收词'**
  String get vocabEmptyHint;

  /// No description provided for @speak.
  ///
  /// In zh, this message translates to:
  /// **'朗读'**
  String get speak;

  /// No description provided for @delete.
  ///
  /// In zh, this message translates to:
  /// **'删除'**
  String get delete;

  /// No description provided for @playableExtNote.
  ///
  /// In zh, this message translates to:
  /// **'支持 mp4/mkv/avi/mov/webm/ts/m2ts/flv/wmv/m4v 等'**
  String get playableExtNote;

  /// No description provided for @sourceKindLocal.
  ///
  /// In zh, this message translates to:
  /// **'本地'**
  String get sourceKindLocal;

  /// No description provided for @sourceKindRemoteFiles.
  ///
  /// In zh, this message translates to:
  /// **'远端文件'**
  String get sourceKindRemoteFiles;

  /// No description provided for @phoneticUk.
  ///
  /// In zh, this message translates to:
  /// **'英'**
  String get phoneticUk;

  /// No description provided for @phoneticUs.
  ///
  /// In zh, this message translates to:
  /// **'美'**
  String get phoneticUs;

  /// No description provided for @selectMediaFolder.
  ///
  /// In zh, this message translates to:
  /// **'选择媒体文件夹'**
  String get selectMediaFolder;

  /// No description provided for @loginRejected.
  ///
  /// In zh, this message translates to:
  /// **'登录被拒绝，请检查用户名和密码。'**
  String get loginRejected;

  /// No description provided for @loginExpired.
  ///
  /// In zh, this message translates to:
  /// **'登录已失效，请重新登录'**
  String get loginExpired;

  /// No description provided for @reloginRequired.
  ///
  /// In zh, this message translates to:
  /// **'此媒体源需要重新登录。'**
  String get reloginRequired;

  /// No description provided for @openLogDirFailed.
  ///
  /// In zh, this message translates to:
  /// **'无法打开日志目录：{path}'**
  String openLogDirFailed(String path);

  /// No description provided for @usedSpace.
  ///
  /// In zh, this message translates to:
  /// **'已占用 {size}'**
  String usedSpace(String size);

  /// No description provided for @versionLabel.
  ///
  /// In zh, this message translates to:
  /// **'当前版本: {version}'**
  String versionLabel(String version);

  /// No description provided for @lastCheckLabel.
  ///
  /// In zh, this message translates to:
  /// **'上次检查: {value}'**
  String lastCheckLabel(String value);

  /// No description provided for @latestVersionWith.
  ///
  /// In zh, this message translates to:
  /// **'最新版本 {version}'**
  String latestVersionWith(String version);

  /// No description provided for @currentVersionWith.
  ///
  /// In zh, this message translates to:
  /// **'当前版本 {version}'**
  String currentVersionWith(String version);

  /// No description provided for @subtitleChineseSimplified.
  ///
  /// In zh, this message translates to:
  /// **'中文（简体）'**
  String get subtitleChineseSimplified;

  /// No description provided for @playbackSequential.
  ///
  /// In zh, this message translates to:
  /// **'顺序播放'**
  String get playbackSequential;

  /// No description provided for @playbackListLoop.
  ///
  /// In zh, this message translates to:
  /// **'列表循环'**
  String get playbackListLoop;

  /// No description provided for @playbackSingleLoop.
  ///
  /// In zh, this message translates to:
  /// **'单个循环'**
  String get playbackSingleLoop;

  /// No description provided for @playbackSingleOnce.
  ///
  /// In zh, this message translates to:
  /// **'单个播放'**
  String get playbackSingleOnce;

  /// No description provided for @cacheFollowLearning.
  ///
  /// In zh, this message translates to:
  /// **'跟随学习模式'**
  String get cacheFollowLearning;

  /// No description provided for @cacheAlways.
  ///
  /// In zh, this message translates to:
  /// **'始终缓存'**
  String get cacheAlways;

  /// No description provided for @cacheOff.
  ///
  /// In zh, this message translates to:
  /// **'不缓存'**
  String get cacheOff;

  /// No description provided for @unknownSource.
  ///
  /// In zh, this message translates to:
  /// **'未知来源'**
  String get unknownSource;

  /// No description provided for @serverAddressWebdav.
  ///
  /// In zh, this message translates to:
  /// **'服务器地址 (http://host:port/dav)'**
  String get serverAddressWebdav;

  /// No description provided for @serverAddressEmby.
  ///
  /// In zh, this message translates to:
  /// **'服务器地址 (http://host:8096)'**
  String get serverAddressEmby;

  /// No description provided for @serverAddressPlex.
  ///
  /// In zh, this message translates to:
  /// **'服务器地址 (http://host:32400,可空)'**
  String get serverAddressPlex;

  /// No description provided for @tabMovies.
  ///
  /// In zh, this message translates to:
  /// **'电影'**
  String get tabMovies;

  /// No description provided for @tabShows.
  ///
  /// In zh, this message translates to:
  /// **'节目'**
  String get tabShows;

  /// No description provided for @sort.
  ///
  /// In zh, this message translates to:
  /// **'排序'**
  String get sort;

  /// No description provided for @add.
  ///
  /// In zh, this message translates to:
  /// **'添加'**
  String get add;

  /// No description provided for @emptyServersHint.
  ///
  /// In zh, this message translates to:
  /// **'还没有媒体服务器，可以添加 Jellyfin、Emby 或 Plex。'**
  String get emptyServersHint;

  /// No description provided for @emptyFileSourcesHint.
  ///
  /// In zh, this message translates to:
  /// **'还没有文件源，可以添加本地文件、目录、WebDAV、SMB、NFS 或 FTP。'**
  String get emptyFileSourcesHint;

  /// No description provided for @localFolder.
  ///
  /// In zh, this message translates to:
  /// **'本地文件夹'**
  String get localFolder;

  /// No description provided for @home.
  ///
  /// In zh, this message translates to:
  /// **'首页'**
  String get home;

  /// No description provided for @nextUpSection.
  ///
  /// In zh, this message translates to:
  /// **'接下来'**
  String get nextUpSection;

  /// No description provided for @myMedia.
  ///
  /// In zh, this message translates to:
  /// **'我的媒体'**
  String get myMedia;

  /// No description provided for @viewAll.
  ///
  /// In zh, this message translates to:
  /// **'查看全部'**
  String get viewAll;

  /// No description provided for @sortAsc.
  ///
  /// In zh, this message translates to:
  /// **'升序'**
  String get sortAsc;

  /// No description provided for @sortDesc.
  ///
  /// In zh, this message translates to:
  /// **'降序'**
  String get sortDesc;

  /// No description provided for @sortNameLabel.
  ///
  /// In zh, this message translates to:
  /// **'名称'**
  String get sortNameLabel;

  /// No description provided for @sortDateAdded.
  ///
  /// In zh, this message translates to:
  /// **'加入日期'**
  String get sortDateAdded;

  /// No description provided for @sortReleaseDate.
  ///
  /// In zh, this message translates to:
  /// **'发行日期'**
  String get sortReleaseDate;

  /// No description provided for @sortYearLabel.
  ///
  /// In zh, this message translates to:
  /// **'年份'**
  String get sortYearLabel;

  /// No description provided for @sortCommunityRating.
  ///
  /// In zh, this message translates to:
  /// **'公众评分'**
  String get sortCommunityRating;

  /// No description provided for @sortCriticRating.
  ///
  /// In zh, this message translates to:
  /// **'影评人评分'**
  String get sortCriticRating;

  /// No description provided for @sortRuntime.
  ///
  /// In zh, this message translates to:
  /// **'播放时长'**
  String get sortRuntime;

  /// No description provided for @sortRandom.
  ///
  /// In zh, this message translates to:
  /// **'随机'**
  String get sortRandom;

  /// No description provided for @filter.
  ///
  /// In zh, this message translates to:
  /// **'筛选'**
  String get filter;

  /// No description provided for @clearFilters.
  ///
  /// In zh, this message translates to:
  /// **'清除筛选'**
  String get clearFilters;

  /// No description provided for @filterGenre.
  ///
  /// In zh, this message translates to:
  /// **'类型'**
  String get filterGenre;

  /// No description provided for @filterYear.
  ///
  /// In zh, this message translates to:
  /// **'年份'**
  String get filterYear;

  /// No description provided for @filterOfficialRating.
  ///
  /// In zh, this message translates to:
  /// **'家长分级'**
  String get filterOfficialRating;

  /// No description provided for @filterPlayState.
  ///
  /// In zh, this message translates to:
  /// **'播放状态'**
  String get filterPlayState;

  /// No description provided for @playedLabel.
  ///
  /// In zh, this message translates to:
  /// **'已播放'**
  String get playedLabel;

  /// No description provided for @unplayedLabel.
  ///
  /// In zh, this message translates to:
  /// **'未播放'**
  String get unplayedLabel;

  /// No description provided for @loadMore.
  ///
  /// In zh, this message translates to:
  /// **'加载更多'**
  String get loadMore;

  /// No description provided for @loadMoreFailed.
  ///
  /// In zh, this message translates to:
  /// **'加载更多失败。'**
  String get loadMoreFailed;

  /// No description provided for @hideFromSidebar.
  ///
  /// In zh, this message translates to:
  /// **'从侧栏隐藏'**
  String get hideFromSidebar;

  /// No description provided for @showInSidebar.
  ///
  /// In zh, this message translates to:
  /// **'在侧栏显示'**
  String get showInSidebar;

  /// No description provided for @danmakuSettings.
  ///
  /// In zh, this message translates to:
  /// **'弹幕设置'**
  String get danmakuSettings;

  /// No description provided for @enableDanmaku.
  ///
  /// In zh, this message translates to:
  /// **'启用弹幕'**
  String get enableDanmaku;

  /// No description provided for @danmakuEnableHint.
  ///
  /// In zh, this message translates to:
  /// **'关闭后播放器中不显示弹幕相关的按钮，也不会自动匹配弹幕。'**
  String get danmakuEnableHint;

  /// No description provided for @danmakuType.
  ///
  /// In zh, this message translates to:
  /// **'弹幕类型'**
  String get danmakuType;

  /// No description provided for @danmakuScroll.
  ///
  /// In zh, this message translates to:
  /// **'滚动'**
  String get danmakuScroll;

  /// No description provided for @danmakuTop.
  ///
  /// In zh, this message translates to:
  /// **'顶部'**
  String get danmakuTop;

  /// No description provided for @danmakuBottom.
  ///
  /// In zh, this message translates to:
  /// **'底部'**
  String get danmakuBottom;

  /// No description provided for @danmakuFixed.
  ///
  /// In zh, this message translates to:
  /// **'固定'**
  String get danmakuFixed;

  /// No description provided for @danmakuColored.
  ///
  /// In zh, this message translates to:
  /// **'彩色'**
  String get danmakuColored;

  /// No description provided for @danmakuSpeed.
  ///
  /// In zh, this message translates to:
  /// **'弹幕速度'**
  String get danmakuSpeed;

  /// No description provided for @danmakuArea.
  ///
  /// In zh, this message translates to:
  /// **'显示区域'**
  String get danmakuArea;

  /// No description provided for @danmakuFontSize.
  ///
  /// In zh, this message translates to:
  /// **'字体大小'**
  String get danmakuFontSize;

  /// No description provided for @danmakuConversion.
  ///
  /// In zh, this message translates to:
  /// **'弹幕简繁转换'**
  String get danmakuConversion;

  /// No description provided for @danmakuBlockRulesTitle.
  ///
  /// In zh, this message translates to:
  /// **'关键词或正则表达式'**
  String get danmakuBlockRulesTitle;

  /// No description provided for @danmakuBlockRulesHint.
  ///
  /// In zh, this message translates to:
  /// **'含有这些关键词、或匹配这些正则表达式的弹幕不显示'**
  String get danmakuBlockRulesHint;

  /// No description provided for @danmaku.
  ///
  /// In zh, this message translates to:
  /// **'弹幕'**
  String get danmaku;

  /// No description provided for @danmakuSearch.
  ///
  /// In zh, this message translates to:
  /// **'搜索弹幕'**
  String get danmakuSearch;

  /// No description provided for @danmakuAdd.
  ///
  /// In zh, this message translates to:
  /// **'添加弹幕'**
  String get danmakuAdd;

  /// No description provided for @danmakuNotLoaded.
  ///
  /// In zh, this message translates to:
  /// **'未加载弹幕'**
  String get danmakuNotLoaded;

  /// No description provided for @danmakuLoading.
  ///
  /// In zh, this message translates to:
  /// **'正在加载弹幕…'**
  String get danmakuLoading;

  /// No description provided for @danmakuLoadFailed.
  ///
  /// In zh, this message translates to:
  /// **'弹幕加载失败'**
  String get danmakuLoadFailed;

  /// No description provided for @danmakuLoadedCount.
  ///
  /// In zh, this message translates to:
  /// **'弹幕已加载：{count} 条弹幕'**
  String danmakuLoadedCount(int count);

  /// No description provided for @danmakuUnparseableFile.
  ///
  /// In zh, this message translates to:
  /// **'无法解析这个弹幕文件。'**
  String get danmakuUnparseableFile;

  /// No description provided for @danmakuEmpty.
  ///
  /// In zh, this message translates to:
  /// **'还没有弹幕'**
  String get danmakuEmpty;

  /// No description provided for @danmakuSearchHint.
  ///
  /// In zh, this message translates to:
  /// **'搜索弹幕…'**
  String get danmakuSearchHint;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
      'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
      'an issue with the localizations generation tool. Please file an issue '
      'on GitHub with a reproducible sample app and the gen-l10n configuration '
      'that was used.');
}
