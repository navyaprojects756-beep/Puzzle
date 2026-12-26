import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LeagueInfo {
  const LeagueInfo({
    required this.id,
    required this.code,
    required this.hostUserId,
    required this.gridSize,
    required this.pointsSchedule,
    this.puzzleId,
    this.storagePath,
  });

  final String id;
  final String code;
  final String hostUserId;
  final int gridSize;
  final String pointsSchedule;
  final String? puzzleId;
  final String? storagePath;

  bool get isHost => hostUserId == FirebaseAuth.instance.currentUser?.uid;
}

class LeaguePlayer {
  const LeaguePlayer(
      {required this.id,
      required this.name,
      required this.handle,
      required this.ready});

  final String id;
  final String name;
  final String handle;
  final bool ready;

  factory LeaguePlayer.fromDocument(
      DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? <String, dynamic>{};
    return LeaguePlayer(
      id: doc.id,
      name: data['displayName'] as String? ?? 'Player',
      handle: data['handle'] as String? ?? data['username'] as String? ?? '',
      ready: data['readyStatus'] as bool? ?? false,
    );
  }
}

class LeagueResult {
  const LeagueResult(
      {required this.id,
      required this.timeMs,
      required this.moves,
      required this.points,
      required this.completed});

  final String id;
  final int timeMs;
  final int moves;
  final int points;
  final bool completed;
}

class UserSearchResult {
  const UserSearchResult(
      {required this.uid, required this.displayName, required this.handle});
  final String uid;
  final String displayName;
  final String handle;
}

class LeagueService {
  LeagueService._();

  static final instance = LeagueService._();
  final _auth = FirebaseAuth.instance;
  final _firestore = FirebaseFirestore.instance;
  final _functions = FirebaseFunctions.instanceFor(region: 'us-central1');
  static const _usernameKey = 'puzzle_league_username';
  static const _displayNameKey = 'puzzle_league_display_name';
  String? _cachedUsername;
  String? _cachedDisplayName;
  String? _cachedHandle;

  Future<User> _ensureUser() async {
    final existing = _auth.currentUser;
    if (existing != null) return existing;
    try {
      final result = await _auth.signInAnonymously();
      return result.user!;
    } on FirebaseAuthException catch (error) {
      final configurationMissing = error.code == 'configuration-not-found' ||
          error.message?.contains('CONFIGURATION_NOT_FOUND') == true;
      if (configurationMissing) {
        throw StateError(
            'Enable Anonymous sign-in in Firebase Console: Authentication > Sign-in method.');
      }
      rethrow;
    }
  }

  Future<String?> currentUsername() async {
    if (_cachedUsername != null) return _cachedUsername;
    final preferences = await SharedPreferences.getInstance();
    final savedUsername = preferences.getString(_usernameKey);
    if (savedUsername != null && savedUsername.isNotEmpty) {
      _cachedUsername = savedUsername;
      return savedUsername;
    }
    await _ensureUser();
    final localUsername = _auth.currentUser?.displayName;
    if (localUsername != null && localUsername.isNotEmpty) {
      _cachedUsername = localUsername;
      await preferences.setString(_usernameKey, localUsername);
      return localUsername;
    }
    final result = await _call('getUserProfile', {});
    final data = Map<String, dynamic>.from(result.data as Map);
    _cachedUsername = data['handle'] as String? ?? data['username'] as String?;
    _cachedHandle = _cachedUsername;
    _cachedDisplayName = data['displayName'] as String? ?? _cachedUsername;
    if (_cachedUsername != null && _cachedUsername!.isNotEmpty) {
      await preferences.setString(_usernameKey, _cachedUsername!);
    }
    return _cachedUsername;
  }

  Future<String> saveUsername(String value) async {
    await _ensureUser();
    final result = await _call('setProfile', {'displayName': value.trim()});
    final data = Map<String, dynamic>.from(result.data as Map);
    final username = data['handle'] as String;
    _cachedUsername = username;
    _cachedHandle = username;
    _cachedDisplayName = data['displayName'] as String? ?? value.trim();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_usernameKey, username);
    await preferences.setString(_displayNameKey, _cachedDisplayName!);
    await _auth.currentUser?.updateDisplayName(_cachedDisplayName);
    return username;
  }

  Future<Map<String, String>?> currentProfile() async {
    await _ensureUser();
    final result = await _call('getUserProfile', {});
    final data = Map<String, dynamic>.from(result.data as Map);
    final handle = data['handle'] as String? ?? data['username'] as String?;
    if (handle == null || handle.isEmpty) return null;
    return {
      'displayName': data['displayName'] as String? ?? handle,
      'handle': handle,
    };
  }

  Future<List<UserSearchResult>> searchUsers(String query) async {
    final result = await _call('searchUsers', {'query': query});
    return (result.data as List)
        .map((raw) {
          final data = Map<String, dynamic>.from(raw as Map);
          return UserSearchResult(
              uid: data['uid'] as String,
              displayName: data['displayName'] as String,
              handle: data['handle'] as String);
        })
        .toList();
  }

  Future<void> sendFriendRequest(String targetUid) async {
    await _call('sendFriendRequest', {'targetUid': targetUid});
  }

  Future<void> registerFcmToken(String token) async {
    await _ensureUser();
    await _call('registerFcmToken', {'token': token});
  }

  Future<List<Map<String, dynamic>>> pendingNotifications() async {
    await _ensureUser();
    final result = await _call('getPendingNotifications', {});
    return (result.data as List)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
  }

  Future<void> respondFriendRequest(String requestId, bool accept) async {
    await _call('respondFriendRequest',
        {'requestId': requestId, 'accept': accept});
  }

  Future<void> sendLeagueInvite(String leagueId, String targetUid) async {
    await _call('sendLeagueInvite',
        {'leagueId': leagueId, 'targetUid': targetUid});
  }

  Stream<List<Map<String, dynamic>>> notifications() async* {
    final user = await _ensureUser();
    yield* _firestore
        .collection('notifications')
        .doc(user.uid)
        .collection('items')
        .orderBy('createdAt', descending: true)
        .limit(50)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => <String, dynamic>{'id': doc.id, ...doc.data()})
            .toList());
  }

  Future<LeagueInfo?> respondLeagueInvite(String inviteId, bool accept) async {
    final result = await _call('respondLeagueInvite',
        {'inviteId': inviteId, 'accept': accept});
    final data = Map<String, dynamic>.from(result.data as Map);
    if (data['accepted'] != true) return null;
    return _leagueFromData(data, fallbackUserId: _auth.currentUser!.uid);
  }

  Future<LeagueInfo> createLeague(
      {required int gridSize, required String pointsSchedule}) async {
    final user = await _ensureUser();
    final username = await currentUsername();
    if (username == null)
      throw StateError('Choose a username before creating a league.');
    final result = await _call('createLeague', {
      'gridSize': gridSize,
      'pointsSchedule': pointsSchedule,
      'username': username,
    });
    return _leagueFromData(result.data, fallbackUserId: user.uid);
  }

  Future<LeagueInfo> joinLeague(String code) async {
    final user = await _ensureUser();
    final username = await currentUsername();
    if (username == null)
      throw StateError('Choose a username before joining a league.');
    final result =
        await _call('joinLeague', {'code': code.trim(), 'username': username});
    return _leagueFromData(result.data, fallbackUserId: user.uid);
  }

  Future<HttpsCallableResult<dynamic>> _call(
      String name, Map<String, dynamic> data) async {
    try {
      return await _functions.httpsCallable(name).call(data);
    } on FirebaseFunctionsException catch (error) {
      throw StateError(error.message ?? 'Could not contact the league server.');
    }
  }

  LeagueInfo _leagueFromData(dynamic raw, {required String fallbackUserId}) {
    final data = Map<String, dynamic>.from(raw as Map);
    return LeagueInfo(
      id: (data['id'] ?? data['leagueId']) as String,
      code: data['code'] as String,
      hostUserId: data['hostUserId'] as String? ?? fallbackUserId,
      gridSize: (data['gridSize'] as num).toInt(),
      pointsSchedule: data['pointsSchedule'] as String? ?? 'standard',
      puzzleId: data['puzzleId'] as String?,
      storagePath: data['storagePath'] as String?,
    );
  }

  Stream<List<LeaguePlayer>> players(String leagueId) {
    return _firestore
        .collection('leagues')
        .doc(leagueId)
        .collection('players')
        .snapshots()
        .map(
          (snapshot) => snapshot.docs.map(LeaguePlayer.fromDocument).toList(),
        );
  }

  Stream<DocumentSnapshot<Map<String, dynamic>>> league(String leagueId) {
    return _firestore.collection('leagues').doc(leagueId).snapshots();
  }

  Future<void> startLeague(LeagueInfo league) async {
    final user = await _ensureUser();
    if (user.uid != league.hostUserId)
      throw StateError('Only the host can start this league.');
    await _call('startLeague', {'leagueId': league.id});
  }

  Future<void> submitLeagueResult(
      {required LeagueInfo league,
      required int timeMs,
      required int moves}) async {
    await _ensureUser();
    await _call('submitLeagueResult', {
      'leagueId': league.id,
      'timeMs': timeMs,
      'moves': moves,
    });
  }

  Future<void> submitLeagueProgress(
      {required LeagueInfo league,
      required int timeMs,
      required int moves}) async {
    await _ensureUser();
    await _call('updateLeagueProgress', {
      'leagueId': league.id,
      'timeMs': timeMs,
      'moves': moves,
    });
  }

  Stream<List<LeagueResult>> results(String leagueId) {
    return _firestore
        .collection('games')
        .doc(leagueId)
        .collection('results')
        .snapshots()
        .map(
      (snapshot) {
        final values = snapshot.docs.map((doc) {
          final data = doc.data();
          return LeagueResult(
            id: doc.id,
            timeMs: (data['validatedCompletionTimeMs'] as num?)?.toInt() ?? 0,
            moves: (data['moveCount'] as num?)?.toInt() ?? 0,
            points: (data['pointsAwarded'] as num?)?.toInt() ?? 0,
            completed: data['completionStatus'] == 'completed',
          );
        }).toList();
        values.sort((a, b) => a.timeMs == b.timeMs
            ? a.moves.compareTo(b.moves)
            : a.timeMs.compareTo(b.timeMs));
        return values;
      },
    );
  }
}
