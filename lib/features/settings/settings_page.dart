import 'package:flutter/material.dart';

import '../../core/domain/installation_identity.dart';
import '../../shared/page_frame.dart';
import '../forja/application/forja_service.dart';
import '../forja/presentation/forja_settings_page.dart';
import '../notifications/application/push_registration_service.dart';
import '../notifications/application/push_relay_pairing_service.dart';
import '../notifications/domain/push_device_registration.dart';
import '../notifications/domain/push_notification_service.dart';
import '../notifications/domain/push_relay_client.dart';
import '../notifications/domain/relay_config_repository.dart';
import '../notifications/presentation/notification_settings_page.dart';
import '../panel_sync/application/panel_sync_service.dart';
import '../panel_sync/presentation/panel_sync_page.dart';
import '../transfer/application/transfer_service.dart';
import '../transfer/presentation/transfer_pages.dart';

/// Settings hub. Services are injected by the app shell (the same instances the
/// bootstrap composed); nothing is created here.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    this.pushService,
    this.pushRelayClient,
    this.pushRelayPairing,
    this.installationIdentity,
    this.pushRegistrations,
    this.relayConfig,
    this.pushRegistration,
    this.panelSync,
    this.transfer,
    this.forja,
  });

  final PushNotificationService? pushService;
  final PushRelayClient? pushRelayClient;
  final PushRelayPairingService? pushRelayPairing;
  final InstallationIdentityRepository? installationIdentity;
  final PushRegistrationRepository? pushRegistrations;
  final RelayConfigRepository? relayConfig;
  final PushRegistrationService? pushRegistration;
  final PanelSyncService? panelSync;
  final TransferService? transfer;
  final ForjaService? forja;

  bool get _notificationsAvailable =>
      pushService != null &&
      pushRelayClient != null &&
      pushRelayPairing != null &&
      installationIdentity != null &&
      pushRegistrations != null &&
      relayConfig != null &&
      pushRegistration != null;

  void _openNotificationSettings(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NotificationSettingsPage(
          pushService: pushService!,
          relayClient: pushRelayClient!,
          pairing: pushRelayPairing!,
          registration: pushRegistration!,
          identityRepo: installationIdentity!,
          registrationRepo: pushRegistrations,
          relayConfig: relayConfig!,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PageFrame(
      title: 'Settings',
      subtitle: 'Security and connection preferences',
      child: Column(children: [
        Card(
          child: ListTile(
            key: const Key('settings-transfer-send'),
            leading: const Icon(Icons.phonelink_lock_outlined),
            title: const Text('Pasar configuración a otro dispositivo'),
            subtitle: Text(transfer != null
                ? 'Servidores, claves y proyectos, cifrados con un código'
                : 'Unavailable: app services are not initialized'),
            trailing: const Icon(Icons.chevron_right),
            enabled: transfer != null,
            onTap: transfer == null
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => SendConfigurationPage(service: transfer!))),
          ),
        ),
        Card(
          child: ListTile(
            key: const Key('settings-transfer-receive'),
            leading: const Icon(Icons.install_mobile_outlined),
            title: const Text('Recibir configuración'),
            subtitle: Text(transfer != null
                ? 'Desde la app de otro dispositivo, como la de Windows'
                : 'Unavailable: app services are not initialized'),
            trailing: const Icon(Icons.chevron_right),
            enabled: transfer != null,
            onTap: transfer == null
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) =>
                        ReceiveConfigurationPage(service: transfer!))),
          ),
        ),
        Card(
          child: ListTile(
            key: const Key('settings-forja'),
            leading: const Icon(Icons.local_fire_department_outlined),
            title: const Text('Forja'),
            subtitle: Text(forja != null
                ? 'Dirección del servidor y token de acceso'
                : 'Unavailable: app services are not initialized'),
            trailing: const Icon(Icons.chevron_right),
            enabled: forja != null,
            onTap: forja == null
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => ForjaSettingsPage(service: forja!))),
          ),
        ),
        Card(
          child: ListTile(
            key: const Key('settings-panel-sync'),
            leading: const Icon(Icons.cloud_sync_outlined),
            title: const Text('Panel web'),
            subtitle: Text(panelSync != null
                ? 'Importá servidores y proyectos preparados en tu panel'
                : 'Unavailable: app services are not initialized'),
            trailing: const Icon(Icons.chevron_right),
            enabled: panelSync != null,
            onTap: panelSync == null
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => PanelSyncPage(service: panelSync!))),
          ),
        ),
        Card(
          child: ListTile(
            key: const Key('settings-push-notifications'),
            leading: const Icon(Icons.notifications_active_outlined),
            title: const Text('Push Notifications'),
            subtitle: Text(_notificationsAvailable
                ? 'Relay URL, pairing, alerts and lock-screen privacy'
                : 'Unavailable: app services are not initialized'),
            trailing: const Icon(Icons.chevron_right),
            enabled: _notificationsAvailable,
            onTap: _notificationsAvailable
                ? () => _openNotificationSettings(context)
                : null,
          ),
        ),
      ]),
    );
  }
}
