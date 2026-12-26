const { initializeApp } = require('firebase-admin/app');
const { getFirestore, FieldValue, Timestamp } = require('firebase-admin/firestore');
const { getStorage } = require('firebase-admin/storage');
const { getMessaging } = require('firebase-admin/messaging');
const crypto = require('crypto');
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

function displayName(value) {
  const name = String(value ?? '').trim().replace(/\s+/g, ' ');
  if (name.length < 2 || name.length > 30) {
    throw new HttpsError('invalid-argument', 'Friendly name must be 2 to 30 characters.');
  }
  return name;
}

function handleBase(value) {
  const base = String(value ?? 'player').toLowerCase().replace(/[^a-z0-9]/g, '').slice(0, 12);
  return base || 'player';
}

function makeHandle(base) {
  return `${handleBase(base)}${crypto.randomBytes(3).toString('hex')}`;
}

async function requireProfileUsername(uid, suppliedUsername) {
  const profile = await db.collection('users').doc(uid).get();
  const data = profile.data() || {};
  let handle = data.handle;
  if (!handle) {
    const name = data.displayName || data.username || 'Player';
    for (let attempt = 0; attempt < 20; attempt += 1) {
      const candidate = makeHandle(name);
      const handleSnap = await db.collection('handles').doc(candidate).get();
      if (!handleSnap.exists) {
        handle = candidate;
        await db.collection('users').doc(uid).set({
          displayName: name,
          displayNameLower: String(name).toLowerCase(),
          handle,
          handleLower: handle.toLowerCase(),
          username: handle,
          usernameKey: handle.toLowerCase(),
          updatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });
        await db.collection('handles').doc(handle).set({ uid, handle, createdAt: FieldValue.serverTimestamp() }, { merge: true });
        break;
      }
    }
  }
  handle = handle || data.username;
  if (!handle || (suppliedUsername && suppliedUsername !== handle && suppliedUsername !== data.username)) {
    throw new HttpsError('failed-precondition', 'Choose a friendly name before playing.');
  }
  return { displayName: data.displayName || data.username || handle, handle };
}

exports.getUserProfile = onCall(async (request) => {
  const uid = requireUser(request);
  const profile = await db.collection('users').doc(uid).get();
  const data = profile.exists ? profile.data() : {};
  return {
    username: data.username ?? null,
    handle: data.handle ?? data.username ?? null,
    displayName: data.displayName ?? data.username ?? null,
  };
});

exports.setProfile = onCall(async (request) => {
  const uid = requireUser(request);
  const name = displayName(request.data?.displayName);
  const profileRef = db.collection('users').doc(uid);
  const profileSnap = await profileRef.get();
  const old = profileSnap.exists ? profileSnap.data() : {};
  let handle = old.handle || old.username;
  if (!handle) {
    for (let attempt = 0; attempt < 20; attempt += 1) {
      const candidate = makeHandle(name);
      const handleSnap = await db.collection('handles').doc(candidate).get();
      if (!handleSnap.exists) {
        handle = candidate;
        break;
      }
    }
  }
  if (!handle) throw new HttpsError('aborted', 'Could not generate a unique handle.');
  const batch = db.batch();
  batch.set(profileRef, {
    displayName: name,
    displayNameLower: name.toLowerCase(),
    handle,
    handleLower: handle.toLowerCase(),
    username: handle,
    usernameKey: handle.toLowerCase(),
    createdAt: old.createdAt || FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  }, { merge: true });
  batch.set(db.collection('handles').doc(handle), { uid, handle, createdAt: FieldValue.serverTimestamp() }, { merge: true });
  batch.set(db.collection('usernames').doc(handle.toLowerCase()), { uid, username: handle, createdAt: FieldValue.serverTimestamp() }, { merge: true });
  await batch.commit();
  return { displayName: name, handle };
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
  const profile = await requireProfileUsername(uid, request.data?.username);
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
      displayName: profile.displayName,
      handle: profile.handle,
      username: profile.handle,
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
  const profile = await requireProfileUsername(uid, request.data?.username);
  const code = String(request.data?.code ?? '').trim();
  if (!/^\d{6}$/.test(code)) throw new HttpsError('invalid-argument', 'League code must contain six digits.');

  const result = await db.collection('leagues').where('leagueCode', '==', code).limit(1).get();
  if (result.empty) throw new HttpsError('not-found', 'League code not found.');
  const league = result.docs[0];
  const data = league.data();
  if (data.status !== 'lobby') throw new HttpsError('failed-precondition', 'This league has already started.');

  await league.ref.collection('players').doc(uid).set({
    displayName: profile.displayName,
    handle: profile.handle,
    username: profile.handle,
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

function friendshipId(a, b) {
  return [a, b].sort().join('_');
}

async function addNotification(uid, type, title, body, payload = {}) {
  const notification = await db.collection('notifications').doc(uid).collection('items').add({
    type, title, body, payload, read: false, createdAt: FieldValue.serverTimestamp(),
  });
  const tokenSnapshot = await db.collection('users').doc(uid).collection('fcmTokens').get();
  const tokens = tokenSnapshot.docs.map((doc) => doc.id).filter(Boolean);
  console.log('notification-token-count', { uid, count: tokens.length });
  if (tokens.length > 0) {
    const data = Object.fromEntries(Object.entries({ type, notificationId: notification.id, ...payload }).map(([key, value]) => [key, String(value)]));
    const sendResult = await getMessaging().sendEachForMulticast({
      tokens,
      notification: { title, body },
      data,
      android: { priority: 'high', notification: { channelId: 'puzzle_league_notifications' } },
    });
    console.log('notification-fcm-result', {
      uid,
      successCount: sendResult.successCount,
      failureCount: sendResult.failureCount,
    });
  }
  console.log('notification-created', { uid, type, notificationId: notification.id });
  return notification.id;
}

exports.registerFcmToken = onCall(async (request) => {
  const uid = requireUser(request);
  const token = String(request.data?.token ?? '').trim();
  if (!token || token.length > 4096) throw new HttpsError('invalid-argument', 'Invalid notification token.');
  await db.collection('users').doc(uid).collection('fcmTokens').doc(token).set({
    updatedAt: FieldValue.serverTimestamp(), platform: request.data?.platform ?? 'mobile',
  }, { merge: true });
  return { registered: true };
});

exports.getPendingNotifications = onCall(async (request) => {
  const uid = requireUser(request);
  console.log('pending-notifications-start', { uid });
  const [friendRequests, leagueInvites] = await Promise.all([
    db.collection('friendRequests').where('receiverId', '==', uid).limit(50).get(),
    db.collection('leagueInvites').where('receiverId', '==', uid).limit(50).get(),
  ]);
  const result = [];
  for (const doc of friendRequests.docs) {
    const data = doc.data();
    if (data.status !== 'pending') continue;
    const sender = (await db.collection('users').doc(data.senderId).get()).data() || {};
    result.push({
      id: `friend_${doc.id}`,
      type: 'friend_request',
      title: 'New follow request',
      body: `${sender.displayName || sender.handle || 'A player'} wants to follow you.`,
      payload: {
        requestId: doc.id,
        senderId: data.senderId,
        senderName: sender.displayName || sender.handle || 'A player',
        senderHandle: sender.handle || '',
      },
      read: false,
    });
  }
  for (const doc of leagueInvites.docs) {
    const data = doc.data();
    if (data.status !== 'pending') continue;
    const league = await db.collection('leagues').doc(data.leagueId).get();
    if (!league.exists || league.data().status !== 'lobby') continue;
    const leagueData = league.data();
    const sender = (await db.collection('users').doc(data.senderId).get()).data() || {};
    result.push({
      id: `invite_${doc.id}`,
      type: 'league_invite',
      title: 'League invitation',
      body: `${sender.displayName || sender.handle || 'A friend'} invited you to league ${leagueData.leagueCode}.`,
      payload: {
        inviteId: doc.id,
        leagueId: data.leagueId,
        leagueCode: leagueData.leagueCode,
        senderId: data.senderId,
        senderName: sender.displayName || sender.handle || 'A friend',
        senderHandle: sender.handle || '',
      },
      read: false,
      createdAt: data.createdAt || null,
    });
  }
  // Only the newest active league invitation from each sender is actionable.
  const latestBySender = new Map();
  for (const item of result.filter((item) => item.type === 'league_invite')) {
    const senderId = item.payload?.senderId || item.id;
    const previous = latestBySender.get(senderId);
    const currentTime = item.createdAt?.toMillis?.() || 0;
    const previousTime = previous?.createdAt?.toMillis?.() || 0;
    if (!previous || currentTime >= previousTime) latestBySender.set(senderId, item);
  }
  const filtered = [...latestBySender.values()].map(({ createdAt, ...item }) => item);
  console.log('pending-notifications-result', { uid, count: filtered.length, ids: filtered.map((item) => item.id) });
  return result.filter((item) => item.type === 'friend_request').concat(filtered);
});

exports.searchUsers = onCall(async (request) => {
  const uid = requireUser(request);
  const query = String(request.data?.query ?? '').trim().toLowerCase();
  if (query.length < 2) return [];
  const [handles, names] = await Promise.all([
    db.collection('users').orderBy('handleLower').startAt(query).endAt(`${query}\uf8ff`).limit(20).get(),
    db.collection('users').orderBy('displayNameLower').startAt(query).endAt(`${query}\uf8ff`).limit(20).get(),
  ]);
  const result = new Map();
  for (const doc of [...handles.docs, ...names.docs]) {
    if (doc.id === uid) continue;
    const data = doc.data();
    result.set(doc.id, { uid: doc.id, displayName: data.displayName || data.handle, handle: data.handle });
  }
  return [...result.values()].slice(0, 20);
});

exports.sendFriendRequest = onCall(async (request) => {
  const uid = requireUser(request);
  const targetUid = String(request.data?.targetUid ?? '');
  console.log('friend-request-start', { senderId: uid, targetUid });
  if (!targetUid || targetUid === uid) throw new HttpsError('invalid-argument', 'Invalid friend target.');
  const target = await db.collection('users').doc(targetUid).get();
  if (!target.exists) throw new HttpsError('not-found', 'User not found.');
  const friendshipRef = db.collection('friendships').doc(friendshipId(uid, targetUid));
  if ((await friendshipRef.get()).exists) return { accepted: true };
  const requestRef = db.collection('friendRequests').doc(`${uid}_${targetUid}`);
  await requestRef.set({ senderId: uid, receiverId: targetUid, status: 'pending', createdAt: FieldValue.serverTimestamp() }, { merge: true });
  const sender = (await db.collection('users').doc(uid).get()).data() || {};
  const notificationId = await addNotification(targetUid, 'friend_request', 'New follow request', `${sender.displayName || sender.handle} wants to follow you.`, {
    requestId: requestRef.id,
    senderId: uid,
    senderName: sender.displayName || sender.handle || 'A player',
    senderHandle: sender.handle || '',
  });
  console.log('friend-request-complete', { senderId: uid, targetUid, requestId: requestRef.id, notificationId });
  return { accepted: true };
});

exports.respondFriendRequest = onCall(async (request) => {
  const uid = requireUser(request);
  const requestId = String(request.data?.requestId ?? '');
  const accept = request.data?.accept === true;
  const ref = db.collection('friendRequests').doc(requestId);
  const snap = await ref.get();
  if (!snap.exists || snap.data().receiverId !== uid || snap.data().status !== 'pending') throw new HttpsError('not-found', 'Friend request not found.');
  const senderId = snap.data().senderId;
  await ref.update({ status: accept ? 'accepted' : 'declined', respondedAt: FieldValue.serverTimestamp() });
  if (accept) await db.collection('friendships').doc(friendshipId(uid, senderId)).set({ users: [uid, senderId], createdAt: FieldValue.serverTimestamp() });
  await addNotification(senderId, accept ? 'friend_accepted' : 'friend_declined', accept ? 'Friend request accepted' : 'Friend request declined', accept ? 'You are now friends.' : 'Your friend request was declined.');
  return { accepted: accept };
});

exports.sendLeagueInvite = onCall(async (request) => {
  const uid = requireUser(request);
  const leagueId = String(request.data?.leagueId ?? '');
  const targetUid = String(request.data?.targetUid ?? '');
  if (!leagueId || !targetUid || targetUid === uid) throw new HttpsError('invalid-argument', 'Invalid league invitation.');
  const friendship = await db.collection('friendships').doc(friendshipId(uid, targetUid)).get();
  if (!friendship.exists) throw new HttpsError('permission-denied', 'You can invite friends only.');
  const league = await db.collection('leagues').doc(leagueId).get();
  if (!league.exists || league.data().hostUserId !== uid || league.data().status !== 'lobby') throw new HttpsError('failed-precondition', 'Only the host can invite to an open league.');
  const oldInvites = await db.collection('leagueInvites')
    .where('senderId', '==', uid)
    .where('receiverId', '==', targetUid)
    .where('status', '==', 'pending')
    .limit(20)
    .get();
  const batch = db.batch();
  for (const oldInvite of oldInvites.docs) {
    if (oldInvite.id !== `${leagueId}_${targetUid}`) {
      batch.update(oldInvite.ref, { status: 'superseded', supersededAt: FieldValue.serverTimestamp() });
    }
  }
  if (!oldInvites.empty) await batch.commit();
  const sender = (await db.collection('users').doc(uid).get()).data() || {};
  const leagueCode = league.data().leagueCode;
  const inviteRef = db.collection('leagueInvites').doc(`${leagueId}_${targetUid}`);
  await inviteRef.set({ leagueId, senderId: uid, receiverId: targetUid, status: 'pending', code: leagueCode, createdAt: FieldValue.serverTimestamp() }, { merge: true });
  await addNotification(targetUid, 'league_invite', 'League invitation', `${sender.displayName || sender.handle || 'A friend'} invited you to league ${leagueCode}.`, {
    inviteId: inviteRef.id,
    leagueId,
    leagueCode,
    senderId: uid,
    senderName: sender.displayName || sender.handle || 'A friend',
    senderHandle: sender.handle || '',
  });
  return { accepted: true };
});

exports.respondLeagueInvite = onCall(async (request) => {
  const uid = requireUser(request);
  const inviteId = String(request.data?.inviteId ?? '');
  const accept = request.data?.accept === true;
  const ref = db.collection('leagueInvites').doc(inviteId);
  const snap = await ref.get();
  if (!snap.exists || snap.data().receiverId !== uid || snap.data().status !== 'pending') throw new HttpsError('not-found', 'League invitation not found.');
  const data = snap.data();
  const leagueRef = db.collection('leagues').doc(data.leagueId);
  const league = await leagueRef.get();
  if (accept && (!league.exists || league.data().status !== 'lobby')) throw new HttpsError('failed-precondition', 'This league is no longer open.');
  if (accept) {
    const profile = (await db.collection('users').doc(uid).get()).data() || {};
    await leagueRef.collection('players').doc(uid).set({ displayName: profile.displayName || profile.handle, handle: profile.handle, username: profile.handle, joinedAt: FieldValue.serverTimestamp(), readyStatus: false, participationStatus: 'joined' }, { merge: true });
  }
  await ref.update({ status: accept ? 'accepted' : 'declined', respondedAt: FieldValue.serverTimestamp() });
  return {
    accepted: accept,
    leagueId: data.leagueId,
    code: data.code,
    ...(accept && league.exists ? {
      hostUserId: league.data().hostUserId,
      gridSize: league.data().gridSize,
      pointsSchedule: league.data().pointsSchedule,
      puzzleId: league.data().puzzleId || null,
      storagePath: league.data().storagePath || null,
    } : {}),
  };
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
