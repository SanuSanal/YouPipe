import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/innertube/models.dart';
import 'package:youpipe/innertube/parsers.dart';

void main() {
  test('reads the active personal channel, delegated channels and disabled entries', () {
    final channels = parseAccountChannels({
      'actions': [
        {
          'accountItem': {
            'accountName': {'simpleText': 'Personal'},
            'isSelected': true,
          },
        },
        {
          'accountItemRenderer': {
            'accountName': {'simpleText': 'Studio'},
            'channelHandle': {'simpleText': '@Studio'},
            'serviceEndpoint': {
              'selectActiveIdentityEndpoint': {
                'supportedTokens': [
                  {
                    'pageIdToken': {'pageId': '123456'},
                  },
                  {
                    'accountSigninToken': {'signinUrl': '/signin?authuser=2'},
                  },
                ],
              },
            },
          },
        },
        {
          'accountItem': {
            'accountName': {'simpleText': 'Hidden'},
            'isDisabled': true,
          },
        },
      ],
    });

    expect(channels.map((channel) => channel.profile.name), ['Personal', 'Studio', 'Hidden']);
    expect(channels.first.selected, isTrue);
    expect(channels[1].pageId, '123456');
    expect(channels[1].accountIndex, 2);
    expect(channels[1].switchUrl.toString(), 'https://www.youtube.com/signin?authuser=2');
    expect(channels[1].enabled, isTrue);
    expect(channels[1].matches(const AccountInfo(name: 'Studio', handle: '@Another')), isFalse);
    expect(channels.last.enabled, isFalse);
  });
}
