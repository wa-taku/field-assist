import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../core/server_link.dart';
import '../l10n/strings.dart';
import 'notice_bar.dart';

/// すべての画面の上に、通信が切れていることと、戻ったことを出す。
///
/// 重ねずに、画面を下げる。重ねると、戻るボタンなどが隠れる。
class LinkFrame extends StatefulWidget {
  const LinkFrame({super.key, required this.link, required this.child});

  final ServerLink link;
  final Widget child;

  @override
  State<LinkFrame> createState() => _LinkFrameState();
}

class _LinkFrameState extends State<LinkFrame> {
  // 画面を開いたときは、切れている間に見えなくなっていたかもしれないので、すぐに確かめる
  late final _lifecycle = AppLifecycleListener(
    onHide: () => widget.link.visible = false,
    onShow: () => widget.link.visible = true,
  );

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.link,
    builder: (context, child) {
      final strings = Strings.of(context), link = widget.link, screen = MediaQuery.of(context);
      final notice = switch (link.use) {
        LinkUse.calling => null, // 通話の画面が、自分で知らせる
        final use when link.offline => NoticeBar.offline(
          title: strings.offline,
          hint: use == LinkUse.asking ? strings.offlineAskHint : strings.offlineHint,
        ),
        _ when link.justBack => NoticeBar.online(title: strings.backOnline),
        _ => null,
      };
      return Column(
        children: [
          if (notice == null)
            const SizedBox.shrink()
          else
            ConstrainedBox(
              // とても大きな文字でも、下の画面を使えるように残す
              constraints: BoxConstraints(maxHeight: screen.size.height * 0.3),
              child: Material(
                color: notice.background,
                child: SafeArea(
                  bottom: false,
                  child: SingleChildScrollView(primary: false, child: notice),
                ),
              ),
            ),
          Expanded(
            child: MediaQuery(
              data: notice == null ? screen : screen.removePadding(removeTop: true),
              // 画面は、同じ入れ物の中で先に描いたものを、読み上げの対象から外す。分けないと、帯が読まれない
              child: Semantics(container: true, child: child),
            ),
          ),
          if (kIsWeb) _glyphs(strings),
        ],
      );
    },
    child: widget.child,
  );

  /// ブラウザは、足りない文字の形を後から取り寄せる。圏外になってからでは間に合わない。
  Widget _glyphs(Strings strings) => Offstage(
    child: SizedBox(
      height: 0,
      child: Text(
        [
          strings.offline,
          strings.offlineHint,
          strings.offlineAskHint,
          strings.offlineCallHint,
          strings.backOnline,
          strings.peerOffline,
          strings.peerOfflineHint,
          strings.videoFrozen,
          strings.saidWhileOffline,
          strings.waitingForLink,
          strings.dontSend,
          strings.reconnecting,
          strings.endedLost,
          strings.endedLostHint,
        ].join(),
      ),
    ),
  );
}

/// 圏外になると表示が変わり、圏外で読めなかったものを、つながったら自分で読み直す画面。
mixin ReloadWhenOnline<T extends StatefulWidget> on State<T> {
  ServerLink get link;

  /// 読めていないなら、読み直す。
  void reload();

  bool _wasOffline = false;

  @override
  void initState() {
    super.initState();
    _wasOffline = link.offline;
    link.addListener(_onLink);
  }

  @override
  void dispose() {
    link.removeListener(_onLink);
    super.dispose();
  }

  void _onLink() {
    if (_wasOffline == link.offline) return;
    _wasOffline = link.offline;
    setState(() {});
    if (!link.offline) reload();
  }
}
