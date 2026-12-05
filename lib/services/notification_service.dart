import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  Future<void> initNotification() async {
    tz.initializeTimeZones();
    _setLocalTimezone();

    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@drawable/naboengslogo');

    const DarwinInitializationSettings initializationSettingsIOS =
        DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        );

    const InitializationSettings initializationSettings =
        InitializationSettings(
          android: initializationSettingsAndroid,
          iOS: initializationSettingsIOS,
        );

    await flutterLocalNotificationsPlugin.initialize(
      settings: initializationSettings,
    );

    if (!kIsWeb && await Permission.notification.isGranted) {
      await syncReminders();
    }
  }

  void _setLocalTimezone() {
    final offsetHours = DateTime.now().timeZoneOffset.inHours;
    String locationName = 'Asia/Jakarta'; // WIB
    if (offsetHours == 8) {
      locationName = 'Asia/Makassar'; // WITA
    } else if (offsetHours == 9) {
      locationName = 'Asia/Jayapura'; // WIT
    }
    tz.setLocalLocation(tz.getLocation(locationName));
  }

  Future<PermissionStatus> requestPermissionAndSchedule([
    String? currentName,
  ]) async {
    if (kIsWeb) return PermissionStatus.denied;

    final status = await Permission.notification.request();

    if (status.isGranted) {
      final androidPlugin = flutterLocalNotificationsPlugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await androidPlugin?.requestExactAlarmsPermission();

      await syncReminders();
    }

    return status;
  }

  /// Menampilkan notifikasi KHUSUS saat kartu tabungan pertama kali dibuat
  Future<void> showFirstTabunganNotification({
    required String namaUser,
    required String namaTabungan,
  }) async {
    if (kIsWeb) return;
    if (!await Permission.notification.isGranted) return;

    final prefs = await SharedPreferences.getInstance();
    final bool sudahPernah =
        prefs.getBool('sudah_notif_tabungan_pertama') ?? false;
    if (sudahPernah) return;

    await prefs.setBool('sudah_notif_tabungan_pertama', true);

    final String sapaanNama = namaUser.trim().isEmpty
        ? 'Sobat'
        : namaUser.trim();
    final String bodyText =
        'Mantap $sapaanNama! Tabungan pertama "$namaTabungan" kamu berhasil dibuat. Yuk mulai rutin nabung!';

    final AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          'naboengs_channel_id',
          'Naboengs Notifications',
          channelDescription: 'Notifikasi aktivitas tabungan naboengs',
          importance: Importance.max,
          priority: Priority.high,
          icon: '@drawable/naboengslogo',
          color: const Color(0xFF2EA98F),
          styleInformation: BigTextStyleInformation(bodyText),
        );

    const DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    final NotificationDetails notificationDetails = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await flutterLocalNotificationsPlugin.show(
      id: 100,
      title: 'Tabungan Pertama Dimulai! 🎯',
      body: bodyText,
      notificationDetails: notificationDetails,
    );
  }

  /// Helper tanggal hari ini format YYYY-MM-DD
  String _todayKey() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  /// Menghasilkan jam & menit acak antara 13:00 (780 menit) s.d 19:00 (1140 menit)
  /// Disandarkan pada tanggal agar konsisten sepanjang hari tersebut.
  Map<String, int> _getRandomTimeForDate(DateTime date) {
    final seed = date.year * 10000 + date.month * 100 + date.day;
    final random = Random(seed);
    final int randomMinuteOfDay = 780 + random.nextInt(1140 - 780 + 1);
    return {'hour': randomMinuteOfDay ~/ 60, 'minute': randomMinuteOfDay % 60};
  }

  /// Pusat sinkronisasi jadwal notifikasi 1 paket (diacak jam & pesannya)
  Future<void> syncReminders({bool adaAktivitasNabungHariIni = false}) async {
    if (kIsWeb) return;

    final prefs = await SharedPreferences.getInstance();

    // Catat tanggal hari ini jika ada aktivitas menambah/menaikkan nominal
    if (adaAktivitasNabungHariIni) {
      await prefs.setString('tanggal_terakhir_nabung', _todayKey());
    }

    // Bersihkan semua jadwal notifikasi harian lama (ID 102 & 103)
    await flutterLocalNotificationsPlugin.cancel(id: 102);
    await flutterLocalNotificationsPlugin.cancel(id: 103);

    if (!await Permission.notification.isGranted) return;

    // 1. Cek apakah masih ada minimal 1 tabungan yang belum tercapai (terkumpul < target)
    final String? jsonString = prefs.getString('data_tabungan');
    bool adaTabunganAktif = false;
    if (jsonString != null) {
      final List<dynamic> listTabungan = jsonDecode(jsonString);
      adaTabunganAktif = listTabungan.any((item) {
        final int terkumpul = (item['terkumpul'] ?? 0) as int;
        final int target = (item['target'] ?? 0) as int;
        return terkumpul < target;
      });
    }

    // Jika semua tabungan sudah tercapai atau belum ada tabungan, matikan total
    if (!adaTabunganAktif) return;

    // 2. Cek apakah hari ini user sudah menabung
    final bool sudahNabungHariIni =
        prefs.getString('tanggal_terakhir_nabung') == _todayKey();

    final String rawName = prefs.getString('nama_pengguna') ?? '';
    final String nama = rawName.trim().isEmpty ? 'Sobat' : rawName.trim();

    // 6 Variasi Pesan Gojekable & Friendly (Tanpa sapaan waktu generik)
    final daftarPesan = [
      (
        'Sisihin receh dulu yuk! 💸',
        'Hai $nama! Sisa kembalian hari ini mau disimpen buat targetmu? Yuk buka naboengs sebentar!',
      ),
      (
        'Nabung tipis-tipis, nanti jadi tebal-tebal! ✨',
        'Nabung sedikit-sedikit, lama-lama bisa jadi bukit loh, $nama. Yuk tambah nominal tabunganmu hari ini!',
      ),
      (
        'Udah cek celengan belum? 🎯',
        'Halo $nama! Luangin waktu sebentar yuk buat nyicil target tabungan.',
      ),
      (
        'Lagi santai? Isi dengan menabung yuk ☕',
        'Hai $nama, lagi santai nggak? Yuk sisihin rezeki hari ini ke naboengs sebelum kamu lupa.',
      ),
      (
        'Jangan lupa amankan sisa uang jajan ya! 😎',
        'Ada sisa jajan hari ini? Masukkan ke naboengs biar tabunganmu cepat tercapai, $nama.',
      ),
      (
        'Udah isi tabungan hari ini belum? 🔔',
        'Hai $nama, nabungnya jangan sampai kelewat ya!',
      ),
    ];

    // Pilih pesan diacak berdasarkan hari ini agar stabil
    final now = DateTime.now();
    final messageSeed = now.year * 10000 + now.month * 100 + now.day;
    final randomMessage = Random(messageSeed);
    final pilihPesan = daftarPesan[randomMessage.nextInt(daftarPesan.length)];

    // Tentukan target tanggal & waktu (13:00 - 19:00 diacak)
    DateTime targetDate = now;
    if (sudahNabungHariIni) {
      targetDate = now.add(const Duration(days: 1));
    }

    final timeData = _getRandomTimeForDate(targetDate);
    tz.TZDateTime scheduledDate = tz.TZDateTime(
      tz.local,
      targetDate.year,
      targetDate.month,
      targetDate.day,
      timeData['hour']!,
      timeData['minute']!,
    );

    // Jika waktu acak hari ini sudah terlewat, geser ke besok
    if (!sudahNabungHariIni &&
        scheduledDate.isBefore(tz.TZDateTime.now(tz.local))) {
      final besok = now.add(const Duration(days: 1));
      final nextTimeData = _getRandomTimeForDate(besok);
      scheduledDate = tz.TZDateTime(
        tz.local,
        besok.year,
        besok.month,
        besok.day,
        nextTimeData['hour']!,
        nextTimeData['minute']!,
      );
    }

    // Jadwalkan 1 notifikasi tunggal paket harian
    await _scheduleSingleUnified(
      id: 102, // Menggunakan ID 102 sebagai kanal tunggal utama
      title: pilihPesan.$1,
      body: pilihPesan.$2,
      scheduledDate: scheduledDate,
    );
  }

  Future<void> _scheduleSingleUnified({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
  }) async {
    final AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          'naboengs_daily_channel_v4',
          'Pengingat Harian Naboengs',
          channelDescription: 'Pengingat menabung fleksibel harian',
          importance: Importance.max,
          priority: Priority.high,
          icon: '@drawable/naboengslogo',
          color: const Color(0xFF2EA98F),
          styleInformation: BigTextStyleInformation(body),
        );

    const DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    final NotificationDetails notificationDetails = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    final androidPlugin = flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    final bool canExact =
        await androidPlugin?.canScheduleExactNotifications() ?? false;

    await flutterLocalNotificationsPlugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: scheduledDate,
      notificationDetails: notificationDetails,
      androidScheduleMode: canExact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.time,
    );
  }
}
