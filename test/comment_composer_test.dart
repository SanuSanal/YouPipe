import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/features/account/account.dart';
import 'package:youpipe/features/watch/watch_details.dart';
import 'package:youpipe/innertube/innertube.dart';
import 'package:youpipe/providers.dart';
import 'package:youpipe/ui/theme/yt_theme.dart';

class _Account extends AuthController {
  @override
  Future<AuthState> build() async => const AuthState(signedIn: true, account: AccountInfo(name: 'Studio'));
}

class _Comments extends InnerTube {
  final sent = <({String params, String text, bool reply})>[];
  bool failOnce = true;
  String? edited;
  String? deleted;

  @override
  Future<CommentsPage> comments(String videoId) async => const CommentsPage(
    [
      CommentData(
        id: 'parent',
        text: 'Nice video',
        author: 'Viewer',
        published: '1 hour ago',
        replyParams: 'reply-token',
        canReport: true,
      ),
    ],
    null,
    createParams: 'post-token',
  );

  @override
  Future<CommentData?> postComment(String params, String text, {bool reply = false}) async {
    sent.add((params: params, text: text, reply: reply));
    if (failOnce) {
      failOnce = false;
      throw InnerTubeException('Service unavailable');
    }
    return CommentData(id: params, text: text, author: 'Studio', isOwn: true);
  }

  @override
  Future<void> editComment(String videoId, CommentData comment, String text) async => edited = text;

  @override
  Future<void> deleteComment(String videoId, CommentData comment) async => deleted = comment.id;
}

void main() {
  testWidgets('posts and replies using distinct actions and keeps the draft on failure', (tester) async {
    final client = _Comments();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [innerTubeProvider.overrideWithValue(client), authProvider.overrideWith(_Account.new)],
        child: MaterialApp(
          theme: buildYtTheme(Brightness.dark),
          home: Scaffold(
            body: CommentsPanel(videoId: 'video', onClose: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final author = tester.getRect(find.text('Viewer'));
    final time = tester.getRect(find.text('· 1 hour ago'));
    final menu = tester.getRect(find.byTooltip('Comment options'));
    final menuIcon = tester.getRect(
      find.descendant(of: find.byTooltip('Comment options'), matching: find.byType(Icon)),
    );
    expect(time.left - author.right, inInclusiveRange(0.0, 5.0));
    expect(time.center.dy, closeTo(author.center.dy, 1));
    expect(menu.left, greaterThan(time.right + 20));
    expect(menuIcon.center.dy, closeTo(author.center.dy, 2));
    expect(tester.getTopLeft(find.text('Nice video', findRichText: true)).dy - author.bottom, lessThan(10));
    expect(tester.getCenter(find.text('Add a comment')).dy, greaterThan(500));
    await tester.tap(find.text('Add a comment'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(
      find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.label == 'Posting as Studio'),
      findsOneWidget,
    );
    final postButton = find.byWidgetPredicate((widget) => widget is IconButton && widget.tooltip == 'Post comment');
    expect(tester.widget<IconButton>(postButton).onPressed, isNull);
    tester.view.viewInsets = FakeViewPadding(bottom: 240 * tester.view.devicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(find.byType(TextField)).dy, lessThanOrEqualTo(360));

    await tester.enterText(find.byType(TextField), 'A new comment');
    await tester.pump();
    await tester.tap(find.byTooltip('Post comment'));
    await tester.pumpAndSettle();
    expect(find.text('A new comment'), findsOneWidget);
    expect(find.textContaining('could not be confirmed'), findsOneWidget);
    await tester.tap(find.byTooltip('Post comment'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('A new comment', findRichText: true), findsOneWidget);

    await tester.tap(find.byTooltip('Reply'));
    await tester.pumpAndSettle();
    expect(find.text('Replying to Viewer'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'A new reply');
    await tester.pump();
    await tester.tap(find.byTooltip('Send reply'));
    await tester.pumpAndSettle();
    expect(find.text('A new reply', findRichText: true), findsOneWidget);
    expect(client.sent.map((call) => (call.params, call.reply)), [
      ('post-token', false),
      ('post-token', false),
      ('reply-token', true),
    ]);

    final menus = find.byTooltip('Comment options');
    await tester.tap(menus.first);
    await tester.pumpAndSettle();
    expect(find.text('Report'), findsNothing);
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, 'A new comment');
    await tester.enterText(find.byType(TextField), 'Edited comment');
    await tester.pump();
    await tester.tap(find.byTooltip('Save changes'));
    await tester.pumpAndSettle();
    expect(client.edited, 'Edited comment');
    expect(find.text('Edited comment', findRichText: true), findsOneWidget);

    await tester.tap(menus.first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(client.deleted, isNull);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(client.deleted, 'post-token');
    expect(find.text('Edited comment', findRichText: true), findsNothing);

    await tester.tap(menus.first);
    await tester.pumpAndSettle();
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete'), findsNothing);
    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    expect(find.text('Open on YouTube'), findsOneWidget);
  });
}
