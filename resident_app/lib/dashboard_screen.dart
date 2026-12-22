import 'package:resident_app/src/services/resident_private_images.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:ui' show ImageFilter;

import 'package:easy_localization/easy_localization.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'community_wall_screen.dart';
import 'complaints_screen.dart';
import 'profile_screen.dart';
import 'src/screens/emergency_sos_screen.dart';
import 'src/screens/messages_screen.dart';
import 'src/screens/notifications_screen.dart';
import 'events_announcements_screen.dart';
import 'src/services/apartment_images_service.dart';
import 'src/widgets/resident_photo_galleries.dart';
import 'src/services/bill_firestore_service.dart';
import 'src/services/resident_dashboard_data_loader.dart';
import 'src/services/recent_activity_flow_function.dart';
import 'src/services/subscription_entitlement_service.dart';
import 'src/services/tenant_resolution_service.dart';
import 'src/services/visitor_firestore_service.dart';
import 'src/widgets/resident_home_quick_actions.dart';
import 'src/widgets/resident_home_sizing.dart';
import 'src/widgets/resident_home_banner_content.dart';
import 'src/widgets/resident_home_identity_actions.dart';
import 'src/widgets/community_image_slideshow.dart';
import 'src/widgets/resident_notification_button.dart';
import 'src/services/notice_firestore_service.dart';
import 'src/widgets/resident_home_due_payment_content.dart';
import 'src/widgets/resident_home_summary_navigation.dart';
import 'src/widgets/resident_home_summary_card.dart';
import 'src/widgets/community_verification_feedback.dart';
import 'src/services/community_wall_entitlement_policy.dart';
import 'src/services/community_wall_startup_gate.dart';

class DashboardScreen extends StatefulWidget {
  final Function(int)? onTabChange;
  final bool isActive;
  final bool tabletLayout;

  const DashboardScreen({
    super.key,
    this.onTabChange,
    this.isActive = true,
    this.tabletLayout = false,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  static const Color _navy = Color(0xFF082F73);
  static const Color _ink = Color(0xFF0E2247);
  static const Color _muted = Color(0xFF667792);
  static const Color _pageBg = Color(0xFFF7F9FD);

  StreamSubscription<List<String>>? _imageSubscription;
  String? _imageScope;
  final _createUnreadCounts = NoticeFirestoreService.instance.streamUnreadCount;
  late Future<List<dynamic>> _recentActivityFuture;

  final _billService = BillFirestoreService();
  final _visitorService = VisitorFirestoreService();
  final _apartmentImagesService = ApartmentImagesService();

  String _userName = '';
  String _userFlat = '';
  String _organizationName = '';
  bool _isLoading = true;

  Map<String, dynamic>? _upcomingVisitor;
  Map<String, dynamic>? _currentBill;
  String? _profileImageUrl;
  List<String> _bannerImages = [];
  final _communityWallFeedback = CommunityVerificationFeedback();

  @override
  void initState() {
    super.initState();
    _recentActivityFuture = _fetchRecentActivities();
    _loadDashboardData();
  }

  @override
  void didUpdateWidget(covariant DashboardScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive && !widget.isActive) {
      _communityWallFeedback.cancel();
    }
  }

  void _navigateToTab(int index) {
    _communityWallFeedback.cancel();
    widget.onTabChange?.call(index);
  }

  void _prepareForDashboardNavigation() {
    _communityWallFeedback.cancel();
  }

  Future<void> _loadDashboardData() async {
    if (mounted) setState(() => _isLoading = true);
    final tenantName = context.read<TenantResolutionService>().current?.name;

    try {
      final userId = FirebaseAuth.instance.currentUser?.uid;
      if (userId == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      final userDoc = await FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .get();
      if (!userDoc.exists) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      final userData = userDoc.data() as Map<String, dynamic>;
      final userName = userData['name'] ?? '';
      final userFlat = userData['flatLabel'] ?? userData['flatId'] ?? '';
      final userOrganization = (userData['organization'] as String?)?.trim();
      var organizationName = tenantName?.isNotEmpty == true
          ? tenantName!
          : userOrganization?.isNotEmpty == true
          ? userOrganization!
          : '';

      final communityId = (userData['communityId'] as String?)?.trim();
      final dashboardData = await loadResidentDashboardSecondaryData(
        communityId: communityId,
        initialOrganizationName: organizationName,
        loadCommunityName: (id) async {
          final communityDoc = await FirebaseFirestore.instance
              .collection('communities')
              .doc(id)
              .get();
          if (!communityDoc.exists) return null;
          return (communityDoc.data()?['name'] as String?)?.trim();
        },
        loadBills: _billService.getBills,
        loadVisitors: _visitorService.getMyVisitors,
        onCommunityLookupError: (error) => debugPrint(
          'Dashboard community lookup failed for $communityId: $error',
        ),
      );
      organizationName = dashboardData.organizationName;
      final bills = dashboardData.bills;
      final payableBills =
          bills.where((bill) {
            if (BillFirestoreService.isV2Bill(bill)) {
              final outstanding = bill['outstandingAmountMinor'];
              return BillFirestoreService.isV2InrBill(bill) &&
                  outstanding is int &&
                  outstanding > 0;
            }
            return (bill['status'] as String?)?.toLowerCase() == 'pending';
          }).toList()..sort((a, b) {
            DateTime dueDate(Map<String, dynamic> bill) {
              final value = bill['dueDate'];
              return value is Timestamp
                  ? value.toDate()
                  : value is DateTime
                  ? value
                  : DateTime(9999);
            }

            return dueDate(a).compareTo(dueDate(b));
          });
      final currentBill = payableBills.isEmpty ? null : payableBills.first;

      final visitors = dashboardData.visitors;

      final now = DateTime.now();

      final upcomingVisitor =
          visitors.where((visitor) {
            final status = (visitor['status'] as String? ?? '').toLowerCase();
            final denied =
                visitor['securityDeniedAt'] != null ||
                visitor['entryDeniedAt'] != null ||
                status == 'denied';
            final date = _visitorArrival(visitor['expectedArrival']);
            return status == 'expected' &&
                !denied &&
                date != null &&
                !date.isBefore(now);
          }).toList()..sort((a, b) {
            return _visitorArrival(
              a['expectedArrival'],
            )!.compareTo(_visitorArrival(b['expectedArrival'])!);
          });

      if (mounted) {
        setState(() {
          _userName = userName;
          _userFlat = userFlat;
          _organizationName = organizationName;
          _currentBill = currentBill;
          _upcomingVisitor = upcomingVisitor.isEmpty
              ? null
              : upcomingVisitor.first;
          _profileImageUrl =
              userData['profileImageUrl'] as String? ??
              userData['photoUrl'] as String?;
          _isLoading = false;
        });
      }
    } catch (e, stackTrace) {
      debugPrint('Dashboard load error: $e');
      debugPrint('$stackTrace');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tenant = Provider.of<TenantResolutionService>(context);
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final community = tenant.communityId;
    final scope = uid == null || community == null ? null : '$uid/$community';
    if (scope == _imageScope) return;
    _imageScope = scope;
    _bannerImages = [];
    _imageSubscription?.cancel();
    _imageSubscription = scope == null
        ? null
        : _apartmentImagesService
              .streamCommunityImages(community!)
              .listen(
                (images) {
                  if (mounted && _imageScope == scope) {
                    setState(() => _bannerImages = images);
                  }
                },
                onError: (Object _) {
                  if (mounted && _imageScope == scope) {
                    setState(() => _bannerImages = []);
                  }
                },
              );
  }

  @override
  void dispose() {
    _imageSubscription?.cancel();
    _communityWallFeedback.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: widget.tabletLayout ? const Color(0xFFEDF3FA) : _pageBg,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (!widget.tabletLayout) ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
              child: Image.asset(
                'assets/hominode_residential_hero.jpg',
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox.expand(),
              ),
            ),
            if (!widget.tabletLayout) const ColoredBox(color: Color(0xB8F7FAFD)),
            RefreshIndicator(
              onRefresh: () async {
                await _loadDashboardData();
                NoticeFirestoreService.instance.refreshUnreadCount();
              },
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(
                  parent: BouncingScrollPhysics(),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildHeroAndBanner(),
                    SizedBox(height: 12.homeH),
                    if (widget.tabletLayout) ...[
                      _buildSummaryCards(),
                      SizedBox(height: 18.homeH),
                      _buildQuickAccessSection(),
                    ] else ...[
                      _buildQuickAccessSection(),
                      SizedBox(height: 18.homeH),
                      _buildSummaryCards(),
                    ],
                    SizedBox(height: 16.homeH),
                    _buildFacilityBanner(),
                    SizedBox(height: 18.homeH),
                    _buildRecentActivitySection(),
                    SizedBox(height: 110.homeH),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroAndBanner() {
    final topInset = MediaQuery.of(context).padding.top;
    return Padding(
      padding: EdgeInsets.fromLTRB(18.homeW, topInset + 10.homeH, 18.homeW, 8.homeH),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const ResidentHomeLogo(),
              const Spacer(),
              _notificationButton(),
              SizedBox(width: 10.homeW),
              InkWell(
                onTap: () {
                  _prepareForDashboardNavigation();
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const ProfileScreen(),
                    ),
                  );
                },
                borderRadius: BorderRadius.circular(24.homeR),
                child: CircleAvatar(
                  radius: 21.homeR,
                  backgroundColor: Colors.white,
                  backgroundImage: _profileImageUrl?.isNotEmpty == true
                      ? residentImageProvider(_profileImageUrl!)
                      : null,
                  child: _profileImageUrl?.isNotEmpty == true
                      ? null
                      : Icon(Icons.person_outline, color: _navy, size: 24.homeW),
                ),
              ),
            ],
          ),
          SizedBox(height: 17.homeH),
          Text(
            'good_morning'.tr(),
            style: TextStyle(color: _muted, fontSize: 13.homeSp),
          ),
          Text(
            'home_greeting_name'.tr(
              namedArgs: {
                'name': _userName.isEmpty ? 'resident'.tr() : _userName,
              },
            ),
            softWrap: true,
            style: TextStyle(
              color: _ink,
              fontSize: 25.homeSp,
              height: 1.18,
              fontWeight: FontWeight.w800,
            ),
          ),
          SizedBox(height: 7.homeH),
          Row(
            children: [
              Icon(Icons.location_on_outlined, color: _navy, size: 19.homeW),
              SizedBox(width: 5.homeW),
              Expanded(
                child: Text(
                  _organizationName.isEmpty
                      ? 'your_apartment'.tr()
                      : _organizationName,
                  softWrap: true,
                  style: TextStyle(
                    color: _muted,
                    fontSize: 13.homeSp,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                _userFlat.isEmpty ? 'not_set'.tr() : _userFlat,
                style: TextStyle(
                  color: _navy,
                  fontSize: 12.homeSp,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          SizedBox(height: 12.homeH),
          const ResidentHomeEmergencySosButton(),
          SizedBox(height: 15.homeH),
          _communityHeroCard(),
          TextButton.icon(
            icon: const Icon(Icons.photo_library_outlined),
            label: const Text('Community, building and apartment photos'),
            onPressed: () {
              final community = Provider.of<TenantResolutionService>(
                context,
                listen: false,
              ).communityId;
              if (community != null) {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => FractionallySizedBox(
                    heightFactor: .85,
                    child: ResidentPhotoGalleries(communityId: community),
                  ),
                );
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _communityHeroCard() {
    return Container(
      height: ResidentHomeBannerContent.heightFor(context),
      width: double.infinity,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26.homeR),
        color: const Color(0xFFDCE7F0),
        boxShadow: [
          BoxShadow(
            color: _navy.withValues(alpha: .12),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(26.homeR),
        child: CommunityImageSlideshow(
          key: ValueKey(_imageScope),
          images: _bannerImages,
          active: widget.isActive,
          foregroundBuilder: (context, index, count) => Stack(
            children: [
              const Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        Color(0xEDF7FAFC),
                        Color(0xB8F7FAFC),
                        Color(0x087F8FA6),
                      ],
                      stops: [0, .57, 1],
                    ),
                  ),
                ),
              ),
              ResidentHomeBannerContent(
                eyebrow: 'your_community'.tr(),
                headline: 'a_better_tomorrow'.tr(),
                subtitle: 'modern_living_subtitle'.tr(),
                index: index,
                count: count,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _notificationButton() => ResidentNotificationButton(
    key: ValueKey('notifications/$_imageScope'),
    createUnreadCounts: _createUnreadCounts,
    active: widget.isActive && _imageScope != null,
    onTap: () async {
      _prepareForDashboardNavigation();
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const NotificationsScreen()),
      );
      if (mounted) {
        NoticeFirestoreService.instance.refreshUnreadCount();
      }
    },
  );

  Widget _buildSummaryCards() {
    final width = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final visitor = _upcomingVisitor;
    final visitorCard = ResidentHomeSummaryCard(
      icon: Icons.schedule_rounded,
      title: 'upcoming_visitor'.tr(),
      action: 'view_all'.tr(),
      onAction: _openVisitors,
      child: _isLoading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : visitor == null
          ? _informationEmpty(
              Icons.directions_walk_outlined,
              'no_upcoming_visitors'.tr(),
            )
          : _visitorPreview(visitor),
    );
    final bill = _currentBill;
    final due = _billOutstandingLabel(bill);
    final billCard = ResidentHomeSummaryCard(
      icon: Icons.credit_card_outlined,
      title: 'due_payment'.tr(),
      action: 'view_all'.tr(),
      onAction: _openBilling,
      child: _isLoading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : ResidentHomeDuePaymentContent(
              amount: due,
              isEmpty: bill == null,
              billTitle: bill == null
                  ? 'no_current_bill'.tr()
                  : (bill['title']?.toString() ?? 'maintenance_charges'.tr()),
              onViewBilling: _openBilling,
              viewBillingLabel: 'view_billing'.tr(),
            ),
    );

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.homeW),
      child: width < 376 || textScale > 1.2
          ? Column(
              children: [
                visitorCard,
                SizedBox(height: 12.homeH),
                billCard,
              ],
            )
          : IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: visitorCard),
                  SizedBox(width: 12.homeW),
                  Expanded(child: billCard),
                ],
              ),
            ),
    );
  }

  String _billOutstandingLabel(Map<String, dynamic>? bill) {
    if (bill == null) return '—';
    if (BillFirestoreService.isV2Bill(bill)) {
      final minor = bill['outstandingAmountMinor'];
      return minor is int
          ? BillFirestoreService.formatV2BillMinorUnits(bill, minor)
          : '—';
    }
    final amount = (bill['amount'] as num?)?.toDouble() ?? 0;
    return '₹${amount.toStringAsFixed(0)}';
  }

  Widget _visitorPreview(Map<String, dynamic> visitor) {
    final name = visitor['visitorName']?.toString().trim();
    final arrival = visitor['expectedArrival'];
    final date = _visitorArrival(arrival);
    return Row(
      children: [
        CircleAvatar(
          radius: 22.homeR,
          backgroundColor: const Color(0xFFE6EFF7),
          child: Icon(Icons.person_outline, color: _navy, size: 23.homeW),
        ),
        SizedBox(width: 10.homeW),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name?.isNotEmpty == true ? name! : 'visitor'.tr(),
                softWrap: true,
                style: TextStyle(
                  color: _ink,
                  fontSize: 13.homeSp,
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(height: 4.homeH),
              Text(
                date == null
                    ? 'expected_arrival_unavailable'.tr()
                    : _formatArrival(date),
                softWrap: true,
                style: TextStyle(color: _muted, fontSize: 11.5.homeSp),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _formatArrival(DateTime date) =>
      '${date.day}/${date.month} · ${TimeOfDay.fromDateTime(date).format(context)}';

  DateTime? _visitorArrival(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    return null;
  }

  Widget _informationEmpty(IconData icon, String label) => Center(
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, color: _muted.withValues(alpha: .6), size: 27.homeW),
        SizedBox(height: 5.homeH),
        Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(color: _muted, fontSize: 11.5.homeSp),
        ),
      ],
    ),
  );

  Widget _buildFacilityBanner() => Padding(
    padding: EdgeInsets.symmetric(horizontal: 16.homeW),
    child: InkWell(
      onTap: () => _navigateToTab(1),
      borderRadius: BorderRadius.circular(22.homeR),
      child: Container(
        height: 106.homeH * MediaQuery.textScalerOf(context).scale(1),
        padding: EdgeInsets.symmetric(horizontal: 18.homeW),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22.homeR),
          color: const Color(0xFFDCE8F0),
          image: DecorationImage(
            image: _bannerImages.isEmpty
                ? const AssetImage('assets/hominode_residential_hero.jpg')
                : residentImageProvider(_bannerImages.first),
            fit: BoxFit.cover,
          ),
          boxShadow: [
            BoxShadow(
              color: _navy.withValues(alpha: .08),
              blurRadius: 13,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Expanded(
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: 12.homeW, vertical: 9.homeH),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: .78),
                  borderRadius: BorderRadius.circular(16.homeR),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'book_a_facility'.tr(),
                      style: TextStyle(
                        color: _ink,
                        fontSize: 17.homeSp,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      'explore_community_amenities'.tr(),
                      softWrap: true,
                      style: TextStyle(color: _muted, fontSize: 11.5.homeSp),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(width: 8.homeW),
            Container(
              width: 42.homeW,
              height: 42.homeW,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .86),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.arrow_forward_rounded,
                color: _navy,
                size: 22.homeW,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _openCommunityWallIfAllowed() async {
    final tenantResolution = context.read<TenantResolutionService>();
    final communityId = tenantResolution.communityId;
    final uid = FirebaseAuth.instance.currentUser?.uid;

    if (communityId == null || communityId.trim().isEmpty) {
      if (!mounted) return;

      _communityWallFeedback.showNotice(
        context: context,
        message: 'community_resolution_retry'.tr(),
      );
      return;
    }

    if (uid == null) return;

    CommunityWallAccessStatus? accessStatus;
    var responseBecameStale = false;
    var entitlementValidated = false;
    await _communityWallFeedback.run(
      context: context,
      operation: 'home/community-wall-entitlement',
      verify: () async {
        // Keep this entitlement request: readVisibleWall authorizes resident,
        // tenant and moderation scope, but does not enforce subscription access.
        accessStatus = await verifyCommunityWallStartup(
          communityId: communityId,
          uid: uid,
          currentCommunityId: () => tenantResolution.communityId,
          currentUid: () => FirebaseAuth.instance.currentUser?.uid,
          loadEntitlement: (id) =>
              ResidentSubscriptionEntitlementService().getEntitlement(id),
          onAllowed: () => entitlementValidated = true,
        );
        responseBecameStale = accessStatus == null;
      },
      onFailure: (error) {
        _communityWallFeedback.showRetryableNotice(
          context: context,
          message:
              (CommunityWallEntitlementPolicy.classifyFailure(error) ==
                          CommunityWallVerificationFailure.missingSubscription
                      ? 'community_subscription_not_configured'
                      : 'community_wall_verification_error')
                  .tr(),
          retryLabel: 'retry'.tr(),
          onRetry: () => unawaited(_openCommunityWallIfAllowed()),
        );
      },
      onSuccess: () {
        if (responseBecameStale || !entitlementValidated || !mounted) return;
        if (accessStatus != CommunityWallAccessStatus.allowed) {
          showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text('community_unavailable_title'.tr()),
              content: Text(
                accessStatus == CommunityWallAccessStatus.subscriptionInactive
                    ? 'community_subscription_inactive'.tr()
                    : 'community_wall_restricted'.tr(),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text('ok'.tr()),
                ),
              ],
            ),
          );
          return;
        }

        _prepareForDashboardNavigation();
        unawaited(
          Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => const CommunityWallScreen(),
            ),
          ),
        );
      },
    );
  }

  void _openVisitors() {
    _prepareForDashboardNavigation();
    openResidentHomeVisitors(context);
  }

  void _openBilling() {
    _prepareForDashboardNavigation();
    openResidentHomeBillingRoute(context);
  }

  Widget _buildQuickAccessSection() {
    final items = <ResidentHomeAction>[
      ResidentHomeAction(
        icon: Icons.groups_2_outlined,
        label: 'visitors'.tr(),
        iconColor: const Color(0xFF1568E9),
        backgroundColor: const Color(0xFFE7F0FF),
        onTap: _openVisitors,
      ),
      ResidentHomeAction(
        icon: Icons.event_available_outlined,
        label: 'amenities'.tr(),
        iconColor: const Color(0xFF08A760),
        backgroundColor: const Color(0xFFE2F8EA),
        onTap: () => _navigateToTab(1),
      ),
      ResidentHomeAction(
        icon: Icons.credit_card_outlined,
        label: 'billing'.tr(),
        iconColor: const Color(0xFF08A760),
        backgroundColor: const Color(0xFFE2F8EA),
        onTap: () => _navigateToTab(3),
      ),
      ResidentHomeAction(
        icon: Icons.campaign_outlined,
        label: 'announcements'.tr(),
        iconColor: const Color(0xFF1568E9),
        backgroundColor: const Color(0xFFE7F0FF),
        onTap: () {
          _prepareForDashboardNavigation();
          Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) =>
                  const EventsAnnouncementsScreen(announcementsOnly: true),
            ),
          );
        },
      ),
      ResidentHomeAction(
        icon: Icons.groups_rounded,
        label: 'community_wall'.tr(),
        iconColor: const Color(0xFF7848F5),
        backgroundColor: const Color(0xFFEDE5FF),
        onTap: _openCommunityWallIfAllowed,
      ),
      ResidentHomeAction(
        icon: Icons.chat_bubble_outline_rounded,
        label: 'messages'.tr(),
        iconColor: const Color(0xFF1568E9),
        backgroundColor: const Color(0xFFE7F0FF),
        onTap: () {
          _prepareForDashboardNavigation();
          Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => const MessagesScreenEnhanced(),
            ),
          );
        },
      ),
      ResidentHomeAction(
        icon: Icons.support_agent_rounded,
        label: 'complaints'.tr(),
        iconColor: const Color(0xFFF26A21),
        backgroundColor: const Color(0xFFFFEFE4),
        onTap: () {
          _prepareForDashboardNavigation();
          Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => const ComplaintsScreen()),
          );
        },
      ),
      ResidentHomeAction(
        icon: Icons.shield_outlined,
        label: 'security'.tr(),
        iconColor: const Color(0xFF1558D6),
        backgroundColor: const Color(0xFFE7F0FF),
        onTap: () {
          _prepareForDashboardNavigation();
          Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => const EmergencySosScreen()),
          );
        },
      ),
    ];

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.homeW),
      child: ResidentHomeQuickActions(items: items, title: 'quick_access'.tr()),
    );
  }

  Widget _buildRecentActivitySection() {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.homeW),
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(15.homeW, 14.homeH, 15.homeW, 14.homeH),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20.homeR),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF193A65).withValues(alpha: 0.06),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          children: [
            Row(
              children: [
                Text(
                  'recent_activity'.tr(),
                  style: TextStyle(
                    color: _ink,
                    fontSize: 16.homeSp,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                // const Spacer(),
                // TextButton(
                //   onPressed: () {},
                //   style: TextButton.styleFrom(
                //     padding: EdgeInsets.zero,
                //     minimumSize: Size(52.homeW, 30.homeH),
                //     tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                //   ),
                //   child: Text(
                //     'View All',
                //     style: TextStyle(
                //       color: _blue,
                //       fontSize: 13.homeSp,
                //       fontWeight: FontWeight.w700,
                //     ),
                //   ),
                // ),
              ],
            ),
            FutureBuilder<List<dynamic>>(
              future: _recentActivityFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return Padding(
                    padding: EdgeInsets.symmetric(vertical: 24.homeH),
                    child: SizedBox(
                      width: 24.homeW,
                      height: 24.homeW,
                      child: const CircularProgressIndicator(strokeWidth: 2),
                    ),
                  );
                }

                final activities = snapshot.data ?? [];
                if (activities.isEmpty) return _emptyRecentActivity();

                return Column(
                  children: List.generate(
                    activities.length,
                    (index) => Padding(
                      padding: EdgeInsets.only(top: index == 0 ? 6.homeH : 10.homeH),
                      child: _activityItemFromData(activities[index]),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyRecentActivity() {
    return Padding(
      padding: EdgeInsets.fromLTRB(4.homeW, 4.homeH, 4.homeW, 2.homeH),
      child: Row(
        children: [
          Container(
            width: 72.homeW,
            height: 58.homeH,
            decoration: BoxDecoration(
              color: const Color(0xFFF0F5FF),
              borderRadius: BorderRadius.circular(16.homeR),
            ),
            child: Icon(
              Icons.assignment_outlined,
              color: const Color(0xFF75A2F4),
              size: 34.homeW,
            ),
          ),
          SizedBox(width: 14.homeW),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'no_recent_activities'.tr(),
                  style: TextStyle(
                    color: _ink,
                    fontSize: 14.homeSp,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 4.homeH),
                Text(
                  'you_are_all_caught_up'.tr(),
                  style: TextStyle(color: _muted, fontSize: 12.homeSp),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<List<dynamic>> _fetchRecentActivities() async {
    try {
      final result = await RecentActivityFlowFunction.instance
          .fetchRecentActivities(limit: 5);
      return result.success ? result.activities : [];
    } catch (e) {
      debugPrint('Recent activity error: $e');
      return [];
    }
  }

  String _localizedActivityTitle(dynamic activity) {
    final data = activity.data as Map<String, dynamic>? ?? const {};
    switch (activity.activityType) {
      case 'booking':
        return 'activity_booking_title'.tr(
          namedArgs: {'name': (data['amenityName'] ?? 'amenity').toString()},
        );
      case 'visitor':
        return 'activity_visitor_title'.tr(
          namedArgs: {'name': (data['visitorName'] ?? 'unknown').toString()},
        );
      case 'complaint':
        return 'activity_complaint_title'.tr(
          namedArgs: {'category': (data['category'] ?? 'general').toString()},
        );
      default:
        return activity.title as String;
    }
  }

  String _localizedActivitySubtitle(dynamic activity) {
    final data = activity.data as Map<String, dynamic>? ?? const {};
    final date = _localizedRelativeTime(activity.timestamp as DateTime);
    if (activity.activityType == 'visitor') {
      final phone = data['visitorPhone']?.toString() ?? '';
      return phone.isEmpty ? date : '$phone · $date';
    }
    if (activity.activityType == 'complaint') {
      final description = data['description']?.toString() ?? '';
      return description.isEmpty ? date : '$description · $date';
    }
    return date;
  }

  String _localizedRelativeTime(DateTime date) {
    final difference = DateTime.now().difference(date);
    if (difference.inMinutes < 1) return 'just_now'.tr();
    if (difference.inMinutes < 60) {
      return 'minutes_ago'.tr(namedArgs: {'count': '${difference.inMinutes}'});
    }
    if (difference.inHours < 24) {
      return 'hours_ago'.tr(namedArgs: {'count': '${difference.inHours}'});
    }
    if (difference.inDays == 1) return 'yesterday'.tr();
    if (difference.inDays < 7) {
      return 'days_ago'.tr(namedArgs: {'count': '${difference.inDays}'});
    }
    return '${date.day}/${date.month}/${date.year}';
  }

  String _localizedActivityStatus(String status) {
    final key = switch (status.toLowerCase()) {
      'pending' => 'pending',
      'confirmed' => 'confirmed',
      'approved' => 'approved',
      'received' => 'received',
      'rejected' => 'rejected',
      'cancelled' => 'cancelled',
      'paid' || 'settled' => 'paid',
      'partially_paid' || 'partially paid' => 'partially_paid',
      'overdue' => 'overdue',
      'checked_in' || 'checked in' => 'visitor_status_checked_in',
      'checked_out' || 'checked out' => 'visitor_status_checked_out',
      'entry_denied' || 'entry denied' => 'visitor_status_entry_denied',
      'open' => 'open',
      'in_progress' || 'in progress' => 'in_progress',
      'resolved' => 'resolved',
      'closed' => 'closed',
      _ => null,
    };
    return key == null ? status : key.tr();
  }

  Widget _activityItemFromData(dynamic activity) {
    IconData icon;
    Color iconColor;
    Color iconBg;

    if (activity.activityType == 'booking') {
      icon = Icons.calendar_today;
      iconColor = const Color(0xFF7848F5);
      iconBg = const Color(0xFFEDE5FF);
    } else if (activity.activityType == 'visitor') {
      icon = Icons.shield_outlined;
      iconColor = const Color(0xFFF26A21);
      iconBg = const Color(0xFFFFEFE4);
    } else if (activity.activityType == 'complaint') {
      icon = Icons.warning_amber_rounded;
      iconColor = const Color(0xFFE54848);
      iconBg = const Color(0xFFFFE8E8);
    } else {
      icon = Icons.info_outline_rounded;
      iconColor = const Color(0xFF1568E9);
      iconBg = const Color(0xFFE7F0FF);
    }

    final status = activity.statusText.toLowerCase();
    late Color statusColor;
    late Color statusBg;

    if (status.contains('confirmed') ||
        status.contains('approved') ||
        status.contains('received')) {
      statusColor = const Color(0xFF08A760);
      statusBg = const Color(0xFFE2F8EA);
    } else if (status.contains('pending')) {
      statusColor = const Color(0xFFE39513);
      statusBg = const Color(0xFFFFF2D6);
    } else if (status.contains('rejected') || status.contains('cancelled')) {
      statusColor = const Color(0xFFE54848);
      statusBg = const Color(0xFFFFE8E8);
    } else {
      statusColor = const Color(0xFF1568E9);
      statusBg = const Color(0xFFE7F0FF);
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 42.homeW,
          height: 42.homeW,
          decoration: BoxDecoration(
            color: iconBg,
            borderRadius: BorderRadius.circular(13.homeR),
          ),
          child: Icon(icon, color: iconColor, size: 22.homeW),
        ),
        SizedBox(width: 10.homeW),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _localizedActivityTitle(activity),
                softWrap: true,
                style: TextStyle(
                  color: _ink,
                  fontSize: 13.homeSp,
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(height: 2.homeH),
              Text(
                _localizedActivitySubtitle(activity),
                softWrap: true,
                style: TextStyle(
                  color: _muted,
                  fontSize: 11.5.homeSp,
                  height: 1.25,
                ),
              ),
            ],
          ),
        ),
        SizedBox(width: 8.homeW),
        Container(
          padding: EdgeInsets.symmetric(horizontal: 8.homeW, vertical: 5.homeH),
          decoration: BoxDecoration(
            color: statusBg,
            borderRadius: BorderRadius.circular(9.homeR),
          ),
          child: Text(
            _localizedActivityStatus(activity.statusText),
            style: TextStyle(
              color: statusColor,
              fontSize: 10.5.homeSp,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}
