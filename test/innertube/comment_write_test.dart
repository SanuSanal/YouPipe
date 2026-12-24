import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/innertube/innertube.dart';
import 'package:youpipe/innertube/parsers.dart';

Map<String, dynamic> _entity(String id, String text) => {
  'properties': {
    'commentId': id,
    'content': {'content': text},
  },
  'author': {'displayName': 'Studio'},
};

void main() {
  test('reads write tokens from their respective comment and reply actions', () {
    final page = parseComments({
      'onResponseReceivedEndpoints': [
        {
          'reloadContinuationItemsCommand': {
            'continuationItems': [
              {
                'commentsHeaderRenderer': {
                  'createRenderer': {
                    'commentSimpleboxRenderer': {
                      'submitButton': {
                        'buttonRenderer': {
                          'serviceEndpoint': {
                            'createCommentEndpoint': {'createCommentParams': 'post-token'},
                          },
                        },
                      },
                    },
                  },
                },
              },
              {
                'commentThreadRenderer': {
                  'commentViewModel': {
                    'commentViewModel': {'commentKey': 'body', 'toolbarSurfaceKey': 'toolbar'},
                  },
                },
              },
            ],
          },
        },
      ],
      'frameworkUpdates': {
        'entityBatchUpdate': {
          'mutations': [
            {
              'entityKey': 'body',
              'payload': {'commentEntityPayload': _entity('parent-id', 'Hello')},
            },
            {
              'entityKey': 'toolbar',
              'payload': {
                'commentToolbarSurfaceEntityPayload': {
                  'replyCommand': {
                    'dialog': {
                      'commentReplyDialogRenderer': {
                        'replyButton': {
                          'buttonRenderer': {
                            'serviceEndpoint': {
                              'createCommentReplyEndpoint': {'createReplyParams': 'reply-token'},
                            },
                          },
                        },
                      },
                    },
                  },
                },
              },
            },
          ],
        },
      },
    });
    expect(page.createParams, 'post-token');
    expect(page.comments.single.replyParams, 'reply-token');
  });

  test('writes to the correct endpoint with the active channel and checks the result', () async {
    final requests = <RequestOptions>[];
    var status = 'STATUS_SUCCEEDED';
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                data: {
                  'status': status,
                  'frameworkUpdates': {
                    'entityBatchUpdate': {
                      'mutations': [
                        {
                          'payload': {'commentEntityPayload': _entity('new-id', 'Hello')},
                        },
                      ],
                    },
                  },
                },
              ),
            );
          },
        ),
      );
    final yt = InnerTube(dio: dio)..debugDump = (_, _) => fail('Writes should not be dumped');
    await expectLater(yt.postComment('post-token', 'Hello'), throwsA(isA<InnerTubeException>()));
    expect(requests, isEmpty);
    yt
      ..cookie = 'SAPISID=test-cookie'
      ..channelSession = (2, 'studio-page');

    expect((await yt.postComment('post-token', ' Hello '))?.id, 'new-id');
    expect((await yt.postComment('reply-token', 'Hello', reply: true))?.id, 'new-id');
    expect(requests[0].uri.pathSegments.last, 'create_comment');
    expect(requests[0].data['createCommentParams'], 'post-token');
    expect(requests[1].uri.pathSegments.last, 'create_comment_reply');
    expect(requests[1].data['createReplyParams'], 'reply-token');
    expect(requests[1].data['createCommentParams'], isNull);
    expect(requests[1].headers['X-Goog-AuthUser'], '2');
    expect(requests[1].headers['X-Goog-PageId'], 'studio-page');
    const other = CommentData(id: 'other', text: 'Hello', author: 'Viewer');
    await expectLater(yt.editComment('video', other, 'Changed'), throwsA(isA<InnerTubeException>()));
    await expectLater(yt.deleteComment('video', other), throwsA(isA<InnerTubeException>()));
    expect(requests, hasLength(2));
    const own = CommentData(
      id: 'new-id',
      text: 'Hello',
      author: 'Studio',
      isOwn: true,
      editParams: 'edit-token',
      deleteAction: 'delete-token',
    );
    await yt.editComment('video', own, ' Changed ');
    expect(requests[2].uri.pathSegments.last, 'update_comment');
    expect(requests[2].data['updateCommentParams'], 'edit-token');
    expect(requests[2].data['commentText'], 'Changed');
    await yt.deleteComment('video', own);
    expect(requests[3].uri.pathSegments.last, 'perform_comment_action');
    expect(requests[3].data['actions'], ['delete-token']);
    status = 'STATUS_FAILED';
    await expectLater(yt.deleteComment('video', own), throwsA(isA<InnerTubeException>()));
    await expectLater(yt.postComment('reply-token', 'Hello', reply: true), throwsA(isA<InnerTubeException>()));
  });
}
