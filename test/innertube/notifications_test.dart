import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/innertube/innertube.dart';
import 'package:youpipe/innertube/parsers.dart';

void main() {
  test('recognizes a Short when the inbox provides a watch endpoint with a Shorts URL', () {
    final page = parseNotifications({
      'actions': [
        {
          'notificationRenderer': {
            'notificationId': 'short-notice',
            'shortMessage': {'simpleText': 'New Short'},
            'navigationEndpoint': {
              'watchEndpoint': {'videoId': 'short-id'},
              'commandMetadata': {
                'webCommandMetadata': {'url': '/shorts/short-id?feature=push'},
              },
            },
          },
        },
      ],
    });
    expect(page.items.single.videoId, 'short-id');
    expect(page.items.single.isShort, isTrue);
  });

  test('identifies a notification video channel even if the upload is absent from the feed', () {
    final video = parseNotificationVideo({
      'contents': {
        'twoColumnWatchNextResults': {
          'results': {
            'results': {
              'contents': [
                {
                  'videoPrimaryInfoRenderer': {
                    'title': {'simpleText': 'A livestream'},
                  },
                },
                {
                  'videoSecondaryInfoRenderer': {
                    'owner': {
                      'videoOwnerRenderer': {
                        'title': {'simpleText': 'Subscribed channel'},
                        'navigationEndpoint': {
                          'browseEndpoint': {'browseId': 'UC-example'},
                        },
                      },
                    },
                  },
                },
              ],
            },
          },
        },
      },
    }, 'video-id');
    expect(video?.title, 'A livestream');
    expect(video?.channelId, 'UC-example');
  });

  test('requests the inbox and older notices using the selected channel', () async {
    final calls = <RequestOptions>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls.add(options);
            handler.resolve(Response<Map<String, dynamic>>(requestOptions: options, data: {'actions': []}));
          },
        ),
      );
    final yt = InnerTube(dio: dio)
      ..cookie = 'SAPISID=example'
      ..channelSession = (2, 'example-page');
    await yt.notifications();
    await yt.notifications(continuation: 'older');
    expect(calls, hasLength(2));
    for (final call in calls) {
      expect(call.uri.path, endsWith('/browse'));
      expect(call.headers['X-Goog-PageId'], 'example-page');
    }
    expect(calls.first.data['continuation'], isNull);
    expect(calls.first.data['browseId'], 'FEnotifications_inbox');
    expect(calls.last.data['continuation'], 'older');
  });

  test('reads unread video notices from the notification menu once', () {
    final entry = {
      'notificationRenderer': {
        'notificationId': 'notice-1',
        'shortMessage': {'simpleText': 'A channel uploaded a video'},
        'sentTimeText': {'simpleText': '2 hours ago'},
        'read': false,
        'navigationEndpoint': {
          'watchEndpoint': {'videoId': 'dQw4w9WgXcQ'},
        },
      },
    };
    final notices = parseNotifications({
      'actions': [
        {
          'openPopupAction': {
            'popup': [entry, entry],
          },
        },
      ],
    });
    expect(notices.items.single.unread, isTrue);
    expect(notices.items.single.videoId, 'dQw4w9WgXcQ');
    expect(notices.items.single.time, '2 hours ago');
  });

  test('retains older read notices without a notification id and exposes the next page', () {
    final page = parseNotifications({
      'onResponseReceivedActions': [
        {
          'appendContinuationItemsAction': {
            'continuationItems': [
              {
                'notificationRenderer': {
                  'shortMessage': {
                    'runs': [
                      {'text': 'Older comment reply'},
                    ],
                  },
                  'read': true,
                },
              },
              {
                'continuationItemRenderer': {
                  'continuationEndpoint': {
                    'continuationCommand': {'token': 'next-page'},
                  },
                },
              },
            ],
          },
        },
      ],
    });
    expect(page.items.single.message, 'Older comment reply');
    expect(page.items.single.unread, isFalse);
    expect(page.continuation, 'next-page');
  });
}
