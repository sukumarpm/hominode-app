import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:hominode_operations/hominode_operations.dart';
import 'services/admin_service.dart';

class ResidentVehicleManagementScreen extends StatelessWidget {
  const ResidentVehicleManagementScreen({super.key});
  @override
  Widget build(BuildContext context) => CommunityOperationsScreen(
    communityId: AdminService().requireCurrentCommunityId(),
    uid: FirebaseAuth.instance.currentUser?.uid ?? '',
    module: 'vehicles',
  );
}
