import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/innertube/innertube.dart';
import 'package:youpipe/innertube/parsers.dart';

void main() {
  test('reads the matching channel bell entity and sends only the offered options', () {
    final data = {
      'header': {
        'subscribeButtonViewModel': {
          'channelId': 'UC-test',
          'stateEntityStoreKey': 'target-subscription',
          'notificationStateEntityStoreKeys': {'subsNotificationStateKey': 'target-bell'},
          'onShowSubscriptionOptions': {
            'listItemViewModel': {
              'isSelected': false,
              'leadingImage': {
                'sources': [
                  {
                    'clientResource': {'imageName': 'NOTIFICATIONS_ACTIVE'},
                  },
                ],
              },
              'rendererContext': {
                'commandContext': {
                  'onTap': {
                    'innertubeCommand': {
                      'modifyChannelNotificationPreferenceEndpoint': {'params': 'server-all'},
                    },
                  },
                },
              },
            },
          },
        },
      },
      'frameworkUpdates': {
        'entityBatchUpdate': {
          'mutations': [
            {
              'entityKey': 'other-subscription',
              'payload': {
                'subscriptionStateEntity': {'subscribed': false},
              },
            },
            {
              'entityKey': 'target-subscription',
              'payload': {
                'subscriptionStateEntity': {'subscribed': true},
              },
            },
            {
              'entityKey': 'target-bell',
              'payload': {
                'subscriptionNotificationStateEntity': {'state': 'SUBSCRIPTION_NOTIFICATION_STATE_ALL'},
              },
            },
          ],
        },
      },
    };
    final state = parseChannel(data, 'UC-test').subscription!;
    expect(state.subscribed, isTrue);
    expect(state.bell, ChannelBell.all);
    expect(state.bellOptions, {ChannelBell.all: 'server-all'});
    expect(parseChannel(data, 'UC-other').subscription, isNull);
  });

  test('writes the offered bell parameter with the active channel headers', () async {
    final requests = <RequestOptions>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request);
            handler.resolve(Response<Map<String, dynamic>>(requestOptions: request, data: {}));
          },
        ),
      );
    final yt = InnerTube(dio: dio)
      ..cookie = 'SAPISID=example'
      ..channelSession = (2, 'active-page');
    await yt.subscribe('UC-test', params: 'subscribe-token');
    await yt.setChannelBell('server-all');
    await yt.subscribe('UC-test', subscribe: false, params: 'unsubscribe-token');
    expect(requests.map((request) => request.uri.path), [
      '/youtubei/v1/subscription/subscribe',
      '/youtubei/v1/notification/modify_channel_preference',
      '/youtubei/v1/subscription/unsubscribe',
    ]);
    expect(requests.map((request) => request.data['params']), ['subscribe-token', 'server-all', 'unsubscribe-token']);
    expect(requests.every((request) => request.headers['X-Goog-PageId'] == 'active-page'), isTrue);
  });
}
