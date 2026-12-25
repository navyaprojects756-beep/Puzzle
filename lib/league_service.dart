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
      {required this.id, required this.name, required this.ready});

  final String id;
  final String name;
  final bool ready;

  factory LeaguePlayer.fromDocument(
      DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? <String, dynamic>{};
    return LeaguePlayer(
      id: doc.id,
      name: data['displayName'] as String? ?? 'Player',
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

class LeagueService {
  LeagueService._();

  static final instance = LeagueService._();
  final _auth = FirebaseAuth.instance;
  final _firestore = FirebaseFirestore.instance;
  final _functions = FirebaseFunctions.instanceFor(region: 'us-central1');
  static const _usernameKey = 'puzzle_league_username';
  String? _cachedUsername;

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
    _cachedUsername = data['username'] as String?;
    if (_cachedUsername != null && _cachedUsername!.isNotEmpty) {
      await preferences.setString(_usernameKey, _cachedUsername!);
    }
    return _cachedUsername;
  }

  Future<String> saveUsername(String value) async {
    await _ensureUser();
    final result = await _call('setUsername', {'username': value.trim()});
    final data = Map<String, dynamic>.from(result.data as Map);
    final username = data['username'] as String;
    _cachedUsername = username;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_usernameKey, username);
    await _auth.currentUser?.updateDisplayName(username);
    return username;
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
