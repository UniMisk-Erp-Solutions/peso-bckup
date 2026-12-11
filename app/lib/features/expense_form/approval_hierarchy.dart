// Port of the routing half of src/lib/approvalHierarchy.ts.
class HierarchyFlags {
  const HierarchyFlags(this.approvalHierarchy, this.teamLeader, this.executive);
  final bool approvalHierarchy, teamLeader, executive;
}

class Team {
  Team(Map<String, dynamic> r)
      : routingMode = r['routing_mode'] as String?,
        teamLeader = r['team_leader_user_id'] as String?,
        executive = r['executive_user_id'] as String?,
        manager = r['manager_user_id'] as String?;
  final String? routingMode, teamLeader, executive, manager;
}

class Assignment {
  const Assignment(this.tier, this.reviewerId, this.engineerId);
  final String? tier, reviewerId, engineerId;
}

class HierarchyInput {
  HierarchyInput({
    required this.flags,
    required this.team,
    required this.reportingEngineerId,
    required this.reportingSupervisorRole,
    required this.submitterRole,
    required this.fallbackAdminUserId,
  });
  final HierarchyFlags flags;
  final Team? team;
  final String? reportingEngineerId, reportingSupervisorRole, submitterRole, fallbackAdminUserId;
}

List<String> _enabledTiers(HierarchyFlags f) =>
    [if (f.teamLeader) 'team_leader', if (f.executive) 'executive', 'engineer', 'admin'];

String? _reviewerFor(String tier, HierarchyInput i) {
  if (tier == 'team_leader') {
    return (i.reportingSupervisorRole == 'team_leader' ? i.reportingEngineerId : null) ?? i.team?.teamLeader;
  }
  if (tier == 'executive') {
    if (i.reportingSupervisorRole == 'executive' && i.reportingEngineerId != null) return i.reportingEngineerId;
    return i.team?.executive;
  }
  if (tier == 'engineer') {
    final fromSupervisor = i.reportingSupervisorRole == 'engineer' || i.reportingSupervisorRole == 'admin'
        ? i.reportingEngineerId
        : null;
    return fromSupervisor ?? i.team?.manager ?? i.reportingEngineerId;
  }
  return i.fallbackAdminUserId;
}

Assignment _assignmentFor(String tier, String? reviewerId, HierarchyInput i) {
  if (tier == 'admin') return const Assignment('admin', null, null);
  final managing = _reviewerFor('engineer', i);
  return Assignment(tier, reviewerId, tier == 'engineer' ? reviewerId : managing ?? reviewerId);
}

Assignment _nextResolvable(HierarchyInput i, String start) {
  final order = _enabledTiers(i.flags);
  final from = order.indexOf(start);
  for (var n = from < 0 ? 0 : from; n < order.length; n++) {
    final tier = order[n];
    final reviewer = _reviewerFor(tier, i);
    if (tier == 'admin' || (reviewer != null && reviewer.isNotEmpty)) return _assignmentFor(tier, reviewer, i);
  }
  return _assignmentFor('admin', null, i);
}

String? resolveManagingEngineerId(HierarchyInput i) {
  final a = _nextResolvable(i, 'engineer');
  return a.tier == 'engineer' ? a.reviewerId : null;
}

Assignment resolveInitialAssignment(HierarchyInput i) {
  if (!i.flags.approvalHierarchy) return Assignment(null, null, i.reportingEngineerId);
  final order = _enabledTiers(i.flags);
  var start = switch (i.team?.routingMode) {
    'skip_to_admin' => 'admin',
    'skip_to_manager' => 'engineer',
    _ => order.first,
  };
  // Never route to the submitter's own tier.
  final own = const {'team_leader', 'executive', 'engineer'}.contains(i.submitterRole) ? i.submitterRole : null;
  final ownIdx = own == null ? -1 : order.indexOf(own);
  if (ownIdx >= 0) {
    final startIdx = order.indexOf(start);
    var next = startIdx < 0 ? 0 : startIdx;
    if (ownIdx + 1 > next) next = ownIdx + 1;
    start = next < order.length ? order[next] : 'admin';
  }
  return _nextResolvable(i, start);
}
