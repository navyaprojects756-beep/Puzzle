const { initializeApp } = require('firebase-admin/app');
const { getFirestore, FieldValue, Timestamp } = require('firebase-admin/firestore');
const { getStorage } = require('firebase-admin/storage');
const { onCall, HttpsError } = require('firebase-functions/v2/https');

initializeApp();
const db = getFirestore();
const bucket = getStorage().bucket();

function requireUser(request) {
  if (!request.auth) throw new HttpsError('unauthenticated', 'Sign-in is required.');
  return request.auth.uid;
}

async function requireAdmin(request) {
  const uid = requireUser(request);
  const adminDoc = await db.collection('adminUsers').doc(uid).get();
  if (request.auth.token.admin !== true && (!adminDoc.exists || adminDoc.data().enabled !== true)) {
    throw new HttpsError('permission-denied', 'Global Admin permission is required.');
  }
  return uid;
}

function validateGridSize(value) {
  if (value !== 3) throw new HttpsError('invalid-argument', 'Grid size must be 3.');
}

function makeCode() {
  return String(Math.floor(100000 + Math.random() * 900000));
}

function chooseRandom(items) {
  return items[Math.floor(Math.random() * items.length)];
}

function validateUsername(value) {
  const username = String(value ?? '').trim();
  if (!/^[A-Za-z0-9]{3,10}$/.test(username)) {
    throw new HttpsError('invalid-argument', 'Username must be 3 to 10 letters or numbers.');
  }
  return username;
}

function usernameKey(username) {
  return username.toLowerCase();
}

async function requireProfileUsername(uid, suppliedUsername) {
  const profile = await db.collection('users').doc(uid).get();
  const username = profile.exists ? profile.data().username : null;
  if (!username || username !== validateUsername(suppliedUsername)) {
    throw new HttpsError('failed-precondition', 'Choose a username before playing.');
  }
  return username;
}

exports.getUserProfile = onCall(async (request) => {
  const uid = requireUser(request);
  const profile = await db.collection('users').doc(uid).get();
  return { username: profile.exists ? profile.data().username ?? null : null };
});

exports.setUsername = onCall(async (request) => {
  const uid = requireUser(request);
  const username = validateUsername(request.data?.username);
  const profileRef = db.collection('users').doc(uid);
  const usernameRef = db.collection('usernames').doc(usernameKey(username));
  await db.runTransaction(async (transaction) => {
    const profile = await transaction.get(profileRef);
    if (profile.exists && profile.data().username) {
      if (profile.data().username === username) return;
      throw new HttpsError('failed-precondition', 'Your username has already been set.');
    }
    const reserved = await transaction.get(usernameRef);
    if (reserved.exists && reserved.data().uid !== uid) {
      throw new HttpsError('already-exists', 'That username is already taken.');
    }
    transaction.set(profileRef, { username, usernameKey: usernameKey(username), createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    transaction.set(usernameRef, { uid, username, createdAt: FieldValue.serverTimestamp() }, { merge: false });
  });
  return { username };
});

exports.createLeague = onCall(async (request) => {
  const uid = requireUser(request);
  const username = await requireProfileUsername(uid, request.data?.username);
  const gridSize = Number(request.data?.gridSize ?? 3);
  const pointsSchedule = String(request.data?.pointsSchedule ?? 'Standard: completion + placement points');
  validateGridSize(gridSize);
  const publishedPuzzles = await db.collection('puzzleLibrary').where('isPublished', '==', true).get();
  let puzzleId;
  let storagePath;
  const usablePuzzles = publishedPuzzles.docs.filter((doc) => {
    const path = doc.data().storagePath;
    return typeof path === 'string' && path.startsWith('puzzleLibrary/');
  });
  if (usablePuzzles.length > 0) {
    const puzzle = chooseRandom(usablePuzzles);
    puzzleId = puzzle.id;
    storagePath = puzzle.data().storagePath;
  } else {
    const [files] = await bucket.getFiles({ prefix: 'puzzleLibrary/' });
    const imageFiles = files.filter((file) => /\.(jpg|jpeg|png|webp)$/i.test(file.name));
    imageFiles.sort((a, b) => String(b.metadata.updated ?? '').localeCompare(String(a.metadata.updated ?? '')));
    const imageFile = chooseRandom(imageFiles);
    if (!imageFile) {
      throw new HttpsError('failed-precondition', 'Upload at least one image into Firebase Storage folder puzzleLibrary/.');
    }
    storagePath = imageFile.name;
    puzzleId = imageFile.name;
  }

  for (let attempt = 0; attempt < 10; attempt += 1) {
    const code = makeCode();
    const existing = await db.collection('leagues').where('leagueCode', '==', code).limit(1).get();
    if (!existing.empty) continue;

    const leagueRef = db.collection('leagues').doc();
    const batch = db.batch();
    batch.set(leagueRef, {
      leagueCode: code,
      hostUserId: uid,
      status: 'lobby',
      gridSize,
      pointsScheduleId: pointsSchedule,
      puzzleId,
      storagePath,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    batch.set(leagueRef.collection('players').doc(uid), {
      displayName: username,
      username,
      joinedAt: FieldValue.serverTimestamp(),
      readyStatus: true,
      participationStatus: 'joined',
    });
    await batch.commit();
    return { leagueId: leagueRef.id, code, gridSize, pointsSchedule, hostUserId: uid, puzzleId, storagePath };
  }
  throw new HttpsError('aborted', 'Could not create a unique league code.');
});

exports.joinLeague = onCall(async (request) => {
  const uid = requireUser(request);
  const username = await requireProfileUsername(uid, request.data?.username);
  const code = String(request.data?.code ?? '').trim();
  if (!/^\d{6}$/.test(code)) throw new HttpsError('invalid-argument', 'League code must contain six digits.');

  const result = await db.collection('leagues').where('leagueCode', '==', code).limit(1).get();
  if (result.empty) throw new HttpsError('not-found', 'League code not found.');
  const league = result.docs[0];
  const data = league.data();
  if (data.status !== 'lobby') throw new HttpsError('failed-precondition', 'This league has already started.');

  await league.ref.collection('players').doc(uid).set({
    displayName: username,
    username,
    joinedAt: FieldValue.serverTimestamp(),
    readyStatus: false,
    participationStatus: 'joined',
  }, { merge: true });
  return { leagueId: league.id, code, gridSize: data.gridSize, pointsSchedule: data.pointsScheduleId, hostUserId: data.hostUserId, puzzleId: data.puzzleId, storagePath: data.storagePath };
});

exports.startLeague = onCall(async (request) => {
  const uid = requireUser(request);
  const leagueId = String(request.data?.leagueId ?? '');
  if (!leagueId) throw new HttpsError('invalid-argument', 'League ID is required.');
  const leagueRef = db.collection('leagues').doc(leagueId);
  const leagueSnap = await leagueRef.get();
  if (!leagueSnap.exists) throw new HttpsError('not-found', 'League not found.');
  const league = leagueSnap.data();
  if (league.hostUserId !== uid) throw new HttpsError('permission-denied', 'Only the host can start the league.');
  if (league.status !== 'lobby') throw new HttpsError('failed-precondition', 'League is not in the lobby.');

  const scheduledStartAt = Timestamp.fromMillis(Date.now() + 5000);
  const batch = db.batch();
  batch.update(leagueRef, { status: 'starting', scheduledStartAt, gameId: leagueId, updatedAt: FieldValue.serverTimestamp() });
  batch.set(db.collection('games').doc(leagueId), {
    leagueId,
    gridSize: league.gridSize,
    puzzleId: league.puzzleId,
    storagePath: league.storagePath,
    status: 'active',
    shuffleAlgorithmVersion: 'server-v1',
    officialStartAt: scheduledStartAt,
    createdAt: FieldValue.serverTimestamp(),
  });
  await batch.commit();
  return { scheduledStartAt: scheduledStartAt.toMillis() };
});

exports.submitLeagueResult = onCall(async (request) => {
  const uid = requireUser(request);
  const leagueId = String(request.data?.leagueId ?? '');
  const timeMs = Number(request.data?.timeMs);
  const moves = Number(request.data?.moves);
  if (!leagueId || !Number.isFinite(timeMs) || !Number.isFinite(moves)) {
    throw new HttpsError('invalid-argument', 'League result data is incomplete.');
  }
  if (timeMs < 0 || moves < 0) throw new HttpsError('invalid-argument', 'Result values cannot be negative.');

  const resultRef = db.collection('games').doc(leagueId).collection('results').doc(uid);
  const pointsRef = db.collection('pointsAccounts').doc(uid);
  const ledgerRef = db.collection('pointsLedger').doc(`${leagueId}_${uid}`);
  await db.runTransaction(async (transaction) => {
    const oldResult = await transaction.get(resultRef);
    if (oldResult.exists && oldResult.data().completionStatus === 'completed') return;
    const account = await transaction.get(pointsRef);
    const current = account.exists ? account.data() : {};
    const points = 10;
    transaction.set(resultRef, {
      completionStatus: 'completed',
      serverReceivedAt: FieldValue.serverTimestamp(),
      moveCount: Math.floor(moves),
      validatedCompletionTimeMs: Math.floor(timeMs),
      validationStatus: 'accepted',
      pointsAwarded: points,
    }, { merge: true });
    transaction.set(ledgerRef, {
      userId: uid,
      gameId: leagueId,
      mode: 'league',
      transactionType: 'award',
      pointsDelta: points,
      reason: 'Completed league puzzle',
      idempotencyKey: `${leagueId}_${uid}`,
      createdAt: FieldValue.serverTimestamp(),
    }, { merge: false });
    transaction.set(pointsRef, {
      totalEarned: (current.totalEarned || 0) + points,
      availableInAppPoints: (current.availableInAppPoints || 0) + points,
      updatedAt: FieldValue.serverTimestamp(),
    }, { merge: true });
  });
  return { accepted: true, pointsAwarded: 10 };
});

exports.updateLeagueProgress = onCall(async (request) => {
  const uid = requireUser(request);
  const leagueId = String(request.data?.leagueId ?? '');
  const timeMs = Number(request.data?.timeMs);
  const moves = Number(request.data?.moves);
  if (!leagueId || !Number.isFinite(timeMs) || !Number.isFinite(moves)) {
    throw new HttpsError('invalid-argument', 'Progress data is incomplete.');
  }
  if (timeMs < 0 || moves < 0) {
    throw new HttpsError('invalid-argument', 'Progress values cannot be negative.');
  }
  const resultRef = db.collection('games').doc(leagueId).collection('results').doc(uid);
  const existing = await resultRef.get();
  if (existing.exists && existing.data().completionStatus === 'completed') return { accepted: true };
  await resultRef.set({
    completionStatus: 'in_progress',
    serverReceivedAt: FieldValue.serverTimestamp(),
    moveCount: Math.floor(moves),
    validatedCompletionTimeMs: Math.floor(timeMs),
    validationStatus: 'progress',
    pointsAwarded: 0,
  }, { merge: true });
  return { accepted: true };
});

exports.publishPuzzle = onCall(async (request) => {
  const uid = await requireAdmin(request);
  const title = String(request.data?.title ?? '').trim();
  const category = String(request.data?.category ?? 'General').trim();
  const difficulty = String(request.data?.difficulty ?? 'Medium').trim();
  const storagePath = String(request.data?.storagePath ?? '').trim();
  const attribution = String(request.data?.attribution ?? '').trim();
  if (!title || !storagePath.startsWith('puzzleLibrary/')) {
    throw new HttpsError('invalid-argument', 'Title and a valid puzzle-library image are required.');
  }
  const puzzleRef = db.collection('puzzleLibrary').doc();
  await puzzleRef.set({
    title,
    category,
    difficulty,
    storagePath,
    attribution,
    isPublished: true,
    uploadedByAdminId: uid,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  return { puzzleId: puzzleRef.id };
});

exports.setPuzzlePublished = onCall(async (request) => {
  await requireAdmin(request);
  const puzzleId = String(request.data?.puzzleId ?? '');
  const isPublished = request.data?.isPublished === true;
  if (!puzzleId) throw new HttpsError('invalid-argument', 'Puzzle ID is required.');
  await db.collection('puzzleLibrary').doc(puzzleId).update({
    isPublished,
    updatedAt: FieldValue.serverTimestamp(),
  });
  return { puzzleId, isPublished };
});

exports.listPublishedPuzzles = onCall(async (request) => {
  requireUser(request);
  const snapshot = await db.collection('puzzleLibrary').where('isPublished', '==', true).get();
  return {
    puzzles: snapshot.docs.map((doc) => ({ id: doc.id, ...doc.data() })),
  };
});
