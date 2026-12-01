'use strict';

const { Store } = require('./store');

function seedDemo() {
  const store = new Store();

  let ali = store.findUserByUsername('ali');
  if (!ali) {
    ali = store.createUser({
      username: 'ali',
      displayName: 'Ali',
      password: 'ali1234',
      avatarColor: '#FF2D6B',
    });
  }

  let malika = store.findUserByUsername('malika');
  if (!malika) {
    malika = store.createUser({
      username: 'malika',
      displayName: 'Malika',
      password: 'malika1234',
      avatarColor: '#C850C0',
    });
  }

  store.createPair(ali.id, malika.id, 'Ali ❤️ Malika');
  store.updateMood(ali.id, 'Seni sog‘indim ❤️');
  store.updateMood(malika.id, 'Uydaman 🏠');

  // Seed live Tashkent GPS coordinates so the interactive partner map lights up immediately
  store.updateLocation(ali.id, {
    lat: 41.3111,
    lng: 69.2797,
    accuracy: 6.0,
    speed: 1.2,
    battery: 86,
    isBackground: true,
  });
  store.updateLocation(malika.id, {
    lat: 41.3046,
    lng: 69.2464,
    accuracy: 5.0,
    speed: 0.0,
    battery: 92,
    isBackground: true,
  });

  const existingMsgs = store.getMessagesBetween(ali.id, malika.id, 10);
  if (existingMsgs.length === 0) {
    store.addMessage({
      senderId: malika.id,
      receiverId: ali.id,
      type: 'text',
      effect: 'love',
      text: 'Salom jonim! Qayerdasan? ❤️',
    });
    store.addMessage({
      senderId: ali.id,
      receiverId: malika.id,
      type: 'text',
      effect: 'love',
      text: 'Amir Temur xiyoboni tarafdaman, xaritada jonli ko‘rinib turibman! Hozir yoningga ketyapman 💕',
    });
    store.addMessage({
      senderId: malika.id,
      receiverId: ali.id,
      type: 'heartbeat',
      effect: 'love',
      text: '❤️ Seni sog‘indim!',
    });
  }

  console.log('Demo seeded: superadmin / SuperAdmin@2026 | ali / ali1234 | malika / malika1234');
}

seedDemo();
