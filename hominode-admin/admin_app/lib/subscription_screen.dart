import 'package:flutter/material.dart';

import 'widgets/standard_header.dart';
import 'widgets/subscription_payment_card.dart';

/// Hominode platform subscription, separate from community bills.
class SubscriptionScreen extends StatelessWidget {
  const SubscriptionScreen({super.key, this.loadContext});

  final Future<Map<String, dynamic>> Function()? loadContext;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F7F7),
      appBar: const PrimaryAppHeader(title: 'Subscriptions'),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: SubscriptionPaymentCard(loadContext: loadContext),
            ),
          ),
        ),
      ),
    );
  }
}
