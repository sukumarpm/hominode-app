import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/services/notice_firestore_service.dart';
import 'package:resident_app/src/services/resident_notification_router.dart';

void main() {
  for (final event in ['visitor_approved', 'visitor_rejected']) {
    for (final delivery in ['sent', 'no_devices', 'failed']) {
      test(
        '$event remains visible in the Resident inbox when push is $delivery',
        () {
          final notification = <String, dynamic>{
            'recipientId': 'host',
            'communityId': 'A',
            'audience': 'resident',
            'role': 'resident',
            'appId': 'resident',
            'type': 'visitor',
            'eventType': event,
            'title': 'Visitor decision',
            'message': 'A visitor decision is available.',
            'deliveryStatus': delivery,
            'isRead': false,
            'createdAt': Timestamp.fromMillisecondsSinceEpoch(1760000000000),
            'data': {
              'visitorId': 'visit',
              'status': event == 'visitor_approved' ? 'approved' : 'rejected',
            },
          };
          final notice = NoticeFirestoreService.eventNotice(
            'notification',
            notification,
            'host',
            'A',
          );
          expect(notice, isNotNull);
          expect(notice!.category, 'visitor');
          expect(notice.content, 'A visitor decision is available.');
          expect(notice.isRead, false);
          expect(
            ResidentNotificationRouter.destinationForNotification(notification),
            ResidentNotificationDestination.notifications,
          );
          expect(
            NoticeFirestoreService.eventNotice(
              'notification',
              notification,
              'other',
              'A',
            ),
            isNull,
          );
          expect(
            NoticeFirestoreService.eventNotice(
              'notification',
              notification,
              'host',
              'B',
            ),
            isNull,
          );
        },
      );
    }
  }
}
