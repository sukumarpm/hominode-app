import 'dart:async';

import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:hominode_notifications/hominode_notifications.dart';
import 'package:provider/provider.dart';

import 'dashboard_screen.dart';
import 'src/screens/visitor_management_screen_new.dart';
import 'maintenance_billing_screen.dart';
import 'events_announcements_screen.dart';
import 'profile_screen.dart';
import 'src/screens/amenities_booking_screen.dart';
import 'src/screens/messages_screen_enhanced.dart';
import 'src/screens/emergency_sos_screen.dart';
import 'complaints_screen.dart';
import 'src/screens/notifications_screen.dart';
import 'src/screens/marketplace_screen.dart';
import 'src/widgets/flat_access_wrapper.dart';
import 'src/widgets/community_verification_feedback.dart';
import 'src/widgets/resident_floating_bottom_navigation.dart';
import 'src/widgets/resident_more_menu.dart';
import 'src/widgets/resident_ipad_shell.dart';
import 'src/widgets/resident_navigation_loading_overlay.dart';
import 'src/services/subscription_entitlement_service.dart';
import 'src/services/tenant_resolution_service.dart';

/// Main Navigation Screen with Smooth Animated Bottom Navigation Bar
/// Uses IndexedStack to preserve state of all screens while switching tabs
/// Wrapped with FlatAccessWrapper for access control
class MainNavigation extends StatefulWidget {
  const MainNavigation({super.key});

  @override
  State<MainNavigation> createState() => _MainNavigationState();
}

class _MainNavigationState extends State<MainNavigation>
    with SingleTickerProviderStateMixin {
  int _currentIndex = 0;
  bool _isNavigationLoading = false;
  ResidentIpadPage? _ipadExtraPage;
  int _ipadSelectionGeneration = 0;
  final _communityAccessFeedback = CommunityVerificationFeedback();
  late AnimationController _animationController;

  // All screens - state is preserved with IndexedStack
  List<Widget> _screens({required bool tablet}) => [
    DashboardScreen(
      onTabChange: _onTabTapped,
      isActive: _currentIndex == 0 && (!tablet || _ipadExtraPage == null),
      tabletLayout: tablet,
    ),
    const AmenitiesBookingScreen(),
    const EventsAnnouncementsScreen(announcementsOnly: true),
    const MaintenanceBillingScreen(),
  ];

  @override
  void initState() {
    super.initState();
    // Initialize animation controller for smooth transitions
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 250),
      vsync: this,
    );
    _animationController.forward();
    unawaited(HominodePushNotifications.instance.activate());
  }

  @override
  void dispose() {
    _communityAccessFeedback.cancel();
    _animationController.dispose();
    super.dispose();
  }

  void _onTabTapped(int index) {
    _ipadSelectionGeneration++;
    if (index != 2) _communityAccessFeedback.cancel();
    if (index == 4) {
      _openMoreMenu();
      return;
    }
    if (index == 2) {
      unawaited(_openCommunityDestination());
      return;
    }

    _switchTab(index);
  }

  Future<void> _withNavigationLoading(Future<void> Function() operation) async {
    if (_isNavigationLoading) return;
    await runWithNavigationLoading<void>(
      onLoadingChanged: (loading) {
        if (mounted) setState(() => _isNavigationLoading = loading);
      },
      operation: operation,
    );
  }

  void _switchTab(int index) {
    if (_currentIndex == index && _ipadExtraPage == null) return;
    _communityAccessFeedback.cancel();

    setState(() {
      _currentIndex = index;
      _ipadExtraPage = null;
    });

    _animationController.reset();
    _animationController.forward();
  }

  Future<void> _openCommunityDestination() async {
    final tenantResolution = context.read<TenantResolutionService>();
    await _communityAccessFeedback.run(
      context: context,
      operation: 'community-tab/community-membership-resolution',
      verify: () async {
        if (tenantResolution.current == null) {
          await _withNavigationLoading(() async {
            await tenantResolution.resolve();
          });
        }
        if (tenantResolution.communityId?.trim().isNotEmpty != true) {
          throw const TenantResolutionException(
            TenantResolutionFailure.communityMissing,
            'Community membership could not be resolved.',
          );
        }
      },
      onFailure: (error) {
        if (error is TenantResolutionException) {
          _communityAccessFeedback.showNotice(
            context: context,
            message: 'community_resolution_error'.tr(),
          );
          return;
        }
        _communityAccessFeedback.showRetryableNotice(
          context: context,
          message: 'community_access_error'.tr(),
          retryLabel: 'retry'.tr(),
          onRetry: () => unawaited(_openCommunityDestination()),
        );
      },
      onSuccess: () => _switchTab(2),
    );
  }

  void _openMoreMenu() {
    _communityAccessFeedback.cancel();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetContext) => ResidentMoreMenu(
        title: 'more'.tr(),
        actions: [
          _moreAction(
            sheetContext,
            Icons.groups_outlined,
            'visitors'.tr(),
            const VisitorManagementScreenNew(),
          ),
          _moreAction(
            sheetContext,
            Icons.campaign_outlined,
            'announcements'.tr(),
            const EventsAnnouncementsScreen(
              announcementsOnly: true,
            ),
          ),
          _moreAction(
            sheetContext,
            Icons.calendar_month_outlined,
            'events'.tr(),
            null,
            onTap: () => _openEventsFromMore(sheetContext),
          ),
          _moreAction(
            sheetContext,
            Icons.chat_bubble_outline,
            'messages'.tr(),
            const MessagesScreenEnhanced(),
          ),
          _moreAction(
            sheetContext,
            Icons.support_agent_outlined,
            'complaints'.tr(),
            const ComplaintsScreen(),
          ),
          _moreAction(
            sheetContext,
            Icons.shield_outlined,
            'security'.tr(),
            const EmergencySosScreen(),
          ),
          _moreAction(
            sheetContext,
            Icons.shopping_bag_outlined,
            'marketplace'.tr(),
            const MarketplaceScreen(),
          ),
          _moreAction(
            sheetContext,
            Icons.person_outline,
            'profile'.tr(),
            const ProfileScreen(),
          ),
          _moreAction(
            sheetContext,
            Icons.notifications_outlined,
            'notifications'.tr(),
            const NotificationsScreen(),
          ),
        ],
      ),
    );
  }

  Widget _moreAction(
    BuildContext sheetContext,
    IconData icon,
    String label,
    Widget? screen, {
    VoidCallback? onTap,
  }) => ResidentMoreMenuAction(
    icon: icon,
    label: label,
    onTap:
        onTap ??
        () {
          Navigator.pop(sheetContext);
          if (screen != null) {
            Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => screen),
            );
          }
        },
  );

  Future<void> _openEventsFromMore(BuildContext sheetContext) async {
    Navigator.pop(sheetContext);
    if (!await _confirmEventsAccess() || !mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => const EventsAnnouncementsScreen(eventsOnly: true),
      ),
    );
  }

  Future<bool> _confirmEventsAccess() async {
    bool? hasAccess;
    await _withNavigationLoading(() async {
      hasAccess = await _checkEventsEntitlement();
    });
    if (!mounted || hasAccess == null) return false;
    if (!hasAccess!) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('events_unavailable_title'.tr()),
          content: Text('events_restricted'.tr()),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text('ok'.tr()),
            ),
          ],
        ),
      );
      return false;
    }
    return true;
  }

  Future<bool?> _checkEventsEntitlement() async {
    final communityId = context.read<TenantResolutionService>().communityId;
    if (communityId == null || communityId.trim().isEmpty) return null;
    try {
      final entitlement = await ResidentSubscriptionEntitlementService()
          .getEntitlement(communityId);
      return entitlement?.canUseFeature('events') == true;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('events_verification_error'.tr())),
        );
      }
      return null;
    }
  }

  ResidentIpadPage get _ipadSelectedPage =>
      _ipadExtraPage ??
      [
        ResidentIpadPage.home,
        ResidentIpadPage.amenities,
        ResidentIpadPage.community,
        ResidentIpadPage.payments,
      ][_currentIndex];

  Future<void> _selectIpadPage(ResidentIpadPage page) async {
    switch (page) {
      case ResidentIpadPage.home:
        _onTabTapped(0);
        return;
      case ResidentIpadPage.amenities:
        _onTabTapped(1);
        return;
      case ResidentIpadPage.community:
        _onTabTapped(2);
        return;
      case ResidentIpadPage.payments:
        _onTabTapped(3);
        return;
      default:
        break;
    }
    if (page == _ipadExtraPage) return;
    final generation = ++_ipadSelectionGeneration;
    _communityAccessFeedback.cancel();
    if (page == ResidentIpadPage.events && !await _confirmEventsAccess()) {
      return;
    }
    if (!mounted || generation != _ipadSelectionGeneration) return;
    setState(() => _ipadExtraPage = page);
  }

  Widget _ipadExtraDestination() {
    // Only mount the selected additional page. The existing four tab pages
    // stay mounted just as in the phone shell.
    switch (_ipadExtraPage) {
      case ResidentIpadPage.visitors:
        return const VisitorManagementScreenNew();
      case ResidentIpadPage.events:
        return const EventsAnnouncementsScreen(eventsOnly: true);
      case ResidentIpadPage.messages:
        return const MessagesScreenEnhanced();
      case ResidentIpadPage.complaints:
        return const ComplaintsScreen();
      case ResidentIpadPage.security:
        return const EmergencySosScreen();
      case ResidentIpadPage.marketplace:
        return const MarketplaceScreen();
      case ResidentIpadPage.profile:
        return const ProfileScreen();
      case ResidentIpadPage.notifications:
        return const NotificationsScreen();
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildIpadNavigation(Widget primary) => ResidentIpadShell(
    selectedPage: _ipadSelectedPage,
    onSelected: (page) => unawaited(_selectIpadPage(page)),
    destinations: [
      ResidentIpadDestination(ResidentIpadPage.home, Icons.home_outlined, 'nav_home'.tr()),
      ResidentIpadDestination(ResidentIpadPage.visitors, Icons.groups_outlined, 'visitors'.tr()),
      ResidentIpadDestination(ResidentIpadPage.amenities, Icons.event_available_outlined, 'nav_facilities'.tr()),
      ResidentIpadDestination(ResidentIpadPage.payments, Icons.credit_card_outlined, 'nav_payments'.tr()),
      ResidentIpadDestination(ResidentIpadPage.community, Icons.campaign_outlined, 'announcements'.tr()),
      ResidentIpadDestination(ResidentIpadPage.events, Icons.calendar_month_outlined, 'events'.tr()),
      ResidentIpadDestination(ResidentIpadPage.messages, Icons.chat_bubble_outline, 'messages'.tr()),
      ResidentIpadDestination(ResidentIpadPage.complaints, Icons.support_agent_outlined, 'complaints'.tr()),
      ResidentIpadDestination(ResidentIpadPage.security, Icons.shield_outlined, 'security'.tr()),
      ResidentIpadDestination(ResidentIpadPage.marketplace, Icons.shopping_bag_outlined, 'marketplace'.tr()),
      ResidentIpadDestination(ResidentIpadPage.profile, Icons.person_outline, 'profile'.tr()),
      ResidentIpadDestination(ResidentIpadPage.notifications, Icons.notifications_outlined, 'notifications'.tr()),
    ],
    child: IndexedStack(
      index: _ipadExtraPage == null ? 0 : 1,
      children: [
        primary,
        KeyedSubtree(
          key: ValueKey(_ipadExtraPage),
          child: _ipadExtraDestination(),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tablet = usesResidentIpadLayout(MediaQuery.sizeOf(context));
    final primary = IndexedStack(
      index: _currentIndex,
      children: _screens(tablet: tablet),
    );
    return FlatAccessWrapper(
      child: ResidentNavigationLoadingOverlay(
        loading: _isNavigationLoading,
        child: Scaffold(
          body: tablet ? _buildIpadNavigation(primary) : primary,
          bottomNavigationBar: tablet ? null : _buildAnimatedBottomNavBar(),
        ),
      ),
    );
  }

  /// Animated Bottom Navigation Bar with smooth transitions
  Widget _buildAnimatedBottomNavBar() {
    return ResidentFloatingBottomNavigation(
      selectedIndex: _currentIndex,
      onSelected: _onTabTapped,
      items: [
        ResidentNavigationItem(
          icon: Icons.home_outlined,
          activeIcon: Icons.home,
          label: 'nav_home'.tr(),
        ),
        ResidentNavigationItem(
          icon: Icons.event_available_outlined,
          activeIcon: Icons.event_available,
          label: 'nav_facilities'.tr(),
        ),
        ResidentNavigationItem(
          icon: Icons.groups_outlined,
          activeIcon: Icons.groups,
          label: 'nav_community'.tr(),
        ),
        ResidentNavigationItem(
          icon: Icons.credit_card_outlined,
          activeIcon: Icons.credit_card,
          label: 'nav_payments'.tr(),
        ),
        ResidentNavigationItem(
          icon: Icons.apps_outlined,
          activeIcon: Icons.apps,
          label: 'nav_more'.tr(),
        ),
      ],
    );
  }
}
