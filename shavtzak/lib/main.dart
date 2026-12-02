import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'firebase_options.dart';
import 'dart:developer' as developer;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show kIsWeb;

// Conditional imports for web-specific functionality
import 'core/app_binding.dart';
import 'core/web/web_stub.dart' if (dart.library.js) 'core/web/web_helper.dart';

// Data layer
import 'data/data_sources/firestore_database.dart';
import 'data/data_sources/logging_database.dart';
import 'data/repositories/team_repository.dart';
import 'data/repositories/event_repository.dart';
import 'data/repositories/assignment_repository.dart';
import 'data/repositories/assignment_label_repository.dart';
import 'data/repositories/user_selection_repository.dart';
import 'data/repositories/checklist_repository.dart';
import 'data/repositories/preset_repository.dart';
import 'data/repositories/task_repository.dart';
import 'data/repositories/team_task_repository.dart';
import 'data/repositories/role_repository.dart';
import 'data/repositories/category_repository.dart';
import 'data/repositories/event_item_repository.dart';
import 'domain/entities/team_member.dart';
import 'core/services/user_cache_service.dart';
import 'core/services/environment_service.dart';
import 'core/services/connectivity_service.dart';
import 'core/services/service_locator.dart';
import 'core/services/backend_api_service.dart';
import 'core/services/drive_service.dart';
import 'core/services/audit_context_service.dart';
import 'core/services/app_version_service.dart';
import 'core/services/firestore_reconnect_service.dart';
import 'presentation/widgets/keep_focused_field_visible.dart';
import 'presentation/widgets/offline_blocking_overlay.dart';
import 'presentation/widgets/feature_stories/feature_stories_gate.dart';
import 'presentation/widgets/version_blocking_overlay.dart';

// Presentation layer
import 'presentation/bloc/team/team_bloc.dart';
import 'presentation/bloc/team/team_event.dart';
import 'presentation/bloc/event/event_bloc.dart';
import 'presentation/bloc/user_selection/user_selection_bloc.dart';
import 'presentation/bloc/user_selection/user_selection_event.dart';
import 'presentation/bloc/user_selection/user_selection_state.dart';
import 'presentation/bloc/calendar_sync/calendar_sync_bloc.dart';
import 'presentation/bloc/calendar_sync/calendar_sync_event.dart';
import 'presentation/bloc/checklist/checklist_bloc.dart';
import 'presentation/bloc/task/task_bloc.dart';
import 'presentation/bloc/team_task/team_task_bloc.dart';
import 'presentation/bloc/preset/preset_bloc.dart';
import 'presentation/bloc/role/role_bloc.dart';
import 'presentation/bloc/role/role_event.dart';
import 'presentation/bloc/category/category_bloc.dart';
import 'presentation/bloc/category/category_event.dart';
import 'presentation/bloc/event_item/event_item_bloc.dart';
import 'presentation/bloc/event_item/event_item_event.dart';

// Router
import 'core/router/app_router.dart';

// Theme
import 'core/theme/app_theme.dart';
import 'core/services/push_notification_service.dart';
import 'presentation/screens/team_task/team_tasks_place.dart';

// Debug
import 'core/debug/logging_bloc_observer.dart';

/// Reopens Firestore's live connection once it is shown to be stuck.
final FirestoreReconnectService _firestoreReconnect = FirestoreReconnectService(
  disableNetwork: () => FirebaseFirestore.instance.disableNetwork(),
  enableNetwork: () => FirebaseFirestore.instance.enableNetwork(),
  // One small document every member can read (the version gate's), read
  // from the server: on the web this goes through the same connection the
  // listeners use, so an answer proves it is alive.
  probe: () => FirebaseFirestore.instance
      .collection('utilities')
      .doc('information')
      .get(const GetOptions(source: Source.server)),
);

Future<void> main() async {
  // CRITICAL: Capture the initial URL hash BEFORE any Flutter code runs (web only)
  // This is needed for the /db route to work correctly
  if (kIsWeb) {
    AppRouter.capturedInitialHash = WebHelper.getWindowLocationHash();
  }

  // Our binding, so the animations play with "reduce motion" on too.
  AppBinding.ensureInitialized();
  Bloc.observer = LoggingBlocObserver();

  // Show loading screen immediately (the HTML splash covers it until the
  // real app's first frame, so it needs no fonts of its own).
  runApp(const LoadingApp());

  // Initialize in background. Rubik loads alongside; the real app waits for
  // it before its first frame, so no text ever renders without its glyphs.
  _initialize(_preloadStartupFonts());
}

/// Helper to time operations
T _timed<T>(String name, T Function() fn) {
  final sw = Stopwatch()..start();
  try {
    final result = fn();
    sw.stop();
    return result;
  } catch (e) {
    sw.stop();
    rethrow;
  }
}

/// Helper to time async operations
Future<T> _timedAsync<T>(String name, Future<T> Function() fn) async {
  final sw = Stopwatch()..start();
  try {
    final result = await fn();
    sw.stop();
    return result;
  } catch (e) {
    sw.stop();
    rethrow;
  }
}

Future<void> _initialize(Future<void> fontsReady) async {
  final totalSw = Stopwatch()..start();

  try {
    // Initialize environment service (detects test vs production from URL)
    _timed('EnvironmentService.init',
        () => EnvironmentService.instance.initialize());

    // For web, capture initial URL hash for environment detection
    if (kIsWeb) {
      _timed('EnvironmentServiceWeb.detectFromUrlHash', () {
        final hash = WebHelper.getWindowLocationHash();
        EnvironmentService.instance
            .updateFromPath(hash.isNotEmpty ? hash.substring(1) : '');
      });
    }

    // Initialize connectivity service (for offline detection in test mode)
    _timed('ConnectivityService.init',
        () => ConnectivityService.instance.initialize());

    // Remove legacy cached config keys. Drive config is backend-only now.
    await _timedAsync('ConfigCache.legacyCleanup', () async {
      await _clearLegacyConfigCacheKeys();
    });

    // Initialize services
    final userCacheService =
        _timed('UserCacheService creation', () => UserCacheService());

    // OPTIMIZATION: Check cache FIRST (async, but fast)
    // If no cached user, we can show whoami immediately without waiting for Firebase
    final hasCachedUser =
        await _timedAsync('UserCacheService.hasCachedUser', () async {
      return await userCacheService.hasCachedUser();
    });

    // Firebase and DB must be sequential (DB depends on Firebase)
    await _timedAsync('Firebase.initializeApp', () async {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    });

    // Force Firestore Web onto the long-polling transport.
    //
    // The default streaming (WebChannel) connection is a single held-open HTTP
    // request the server pushes down. Some proxies/firewalls/network stacks
    // BUFFER such responses, so the browser receives nothing until an internal
    // ~30s deadline fires and the SDK recovers — an intermittent freeze on the
    // first server round-trip (observed on the /user/assignments first paint,
    // where every relation read is server-backed). Long-polling uses discrete
    // requests that each complete normally, so no held-open response can be
    // buffered — removing the failure mode rather than detecting-and-recovering.
    //
    // MUST be set before the first Firestore read (AppVersionService below
    // already reads). Settings are locked once the client has been used.
    if (kIsWeb) {
      FirebaseFirestore.instance.settings = const Settings(
        webExperimentalForceLongPolling: true,
      );
    }

    // Initialize realtime app version guard (non-blocking).
    _timed('AppVersionService.init',
        () => AppVersionService.instance.initialize());

    // Check the live connection when the app comes back into view or the
    // device comes back online; reconnect only if the check gets no answer.
    if (kIsWeb) {
      _firestoreReconnect.watchVisibility();
      var wasOnline = ConnectivityService.instance.isOnline;
      ConnectivityService.instance.addListener(() {
        final isOnline = ConnectivityService.instance.isOnline;
        if (isOnline && !wasOnline) {
          unawaited(_firestoreReconnect.check('online'));
        }
        wasOnline = isOnline;
      });
    }

    final database = _timed('FirestoreDatabase creation',
        () => LoggingDatabase(FirestoreDatabase()));
    await _timedAsync(
        'FirestoreDatabase.initialize', () => database.initialize());

    final bloc = _timed('CalendarSyncBloc creation',
        () => CalendarSyncBloc(database: database));

    _timed('DriveService.init (backend)', () {
      DriveService.instance.initialize();
    });

    // Not awaited: a Cloud Function round-trip (a cold start can take
    // seconds) must not hold up the first screen. The bloc defers anything
    // that arrives before it is initialised (`_syncService == null`).
    unawaited(_fetchCalendarConfigFromBackend().then((calendarConfig) {
      _initializeCalendarBlocWithConfig(
          bloc, calendarConfig ?? const {'calendarId': null});
    }));

    // Initialize repositories
    final repositories = _timed('Repositories creation', () {
      return (
        team: TeamRepository(database),
        event: EventRepository(database),
        assignment: AssignmentRepository(database),
        assignmentLabel: AssignmentLabelRepository(database),
        checklist: ChecklistRepository(database),
        preset: PresetRepository(database),
        task: TaskRepository(database),
        teamTask: TeamTaskRepository(database),
        role: RoleRepository(database),
        category: CategoryRepository(database),
        eventItem: EventItemRepository(database),
        userSelection: UserSelectionRepository(
          database: database,
          userCacheService: userCacheService,
        ),
      );
    });

    // Validate cached user if exists (requires Firebase to be ready)
    TeamMember? preAuthenticatedUser;
    final shouldAttemptSessionRestore = hasCachedUser ||
        await _timedAsync('UserSelectionRepository.hasCachedUser', () async {
          return await repositories.userSelection.hasCachedUser();
        });

    // A returning member opens straight away on the snapshot this device
    // kept of them; the backend confirms the session in the background
    // (RevalidateRestoredSession). Only without a snapshot does the first
    // screen wait on the backend.
    var restoredFromSnapshot = false;
    if (shouldAttemptSessionRestore) {
      preAuthenticatedUser =
          await repositories.userSelection.restoreFromSnapshot();
      restoredFromSnapshot = preAuthenticatedUser != null;
    }

    if (shouldAttemptSessionRestore && !restoredFromSnapshot) {
      try {
        final validatedUser = await _timedAsync(
          'UserSelectionRepository.getCachedUser',
          () async => await repositories.userSelection.getCachedUser(),
        );
        if (validatedUser != null) {
          preAuthenticatedUser = validatedUser;
        } else {
          await userCacheService.clearSelection();
        }
      } catch (e) {
        await userCacheService.clearSelection();
      }
    }

    await fontsReady;

    // Replace loading app with main app
    _timed('runApp(MyApp)', () {
      runApp(MyApp(
        teamRepository: repositories.team,
        eventRepository: repositories.event,
        assignmentRepository: repositories.assignment,
        assignmentLabelRepository: repositories.assignmentLabel,
        checklistRepository: repositories.checklist,
        presetRepository: repositories.preset,
        taskRepository: repositories.task,
        teamTaskRepository: repositories.teamTask,
        roleRepository: repositories.role,
        categoryRepository: repositories.category,
        eventItemRepository: repositories.eventItem,
        userSelectionRepository: repositories.userSelection,
        calendarSyncBloc: bloc,
        preAuthenticatedUser: preAuthenticatedUser,
        revalidateRestoredSession: restoredFromSnapshot,
      ));
    });

    totalSw.stop();

    // Hide the HTML splash screen only after first Flutter frame.
    if (kIsWeb) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _hideSplashScreen();
      });
    }
  } catch (e) {
    totalSw.stop();
    // Show error screen
    runApp(ErrorApp(error: e.toString()));
  }
}

/// Preload critical fonts before first frame to avoid temporary tofu boxes.
Future<void> _preloadStartupFonts() async {
  const fontsToPreload = <({String assetPath, String family})>[
    (assetPath: 'assets/fonts/Rubik-Regular.ttf', family: 'Rubik'),
    (assetPath: 'assets/fonts/Rubik-Medium.ttf', family: 'Rubik'),
    (assetPath: 'assets/fonts/Rubik-Bold.ttf', family: 'Rubik'),
    (assetPath: 'fonts/MaterialIcons-Regular.otf', family: 'MaterialIcons'),
  ];

  try {
    final futures = fontsToPreload.map((font) async {
      final fontData = await rootBundle.load(font.assetPath);
      await ui.loadFontFromList(
        fontData.buffer.asUint8List(),
        fontFamily: font.family,
      );
    });
    await Future.wait(futures);
  } catch (e) {
    developer.log('Startup font preload failed: $e', name: 'Main');
  }
}

/// Hide the HTML splash screen with a fade-out animation (web only)
void _hideSplashScreen() {
  if (!kIsWeb) return;
  WebHelper.hideSplashScreen();
}

class MyApp extends StatelessWidget {
  static int _buildCounter = 0;

  final TeamRepository teamRepository;
  final EventRepository eventRepository;
  final AssignmentRepository assignmentRepository;
  final AssignmentLabelRepository assignmentLabelRepository;
  final ChecklistRepository checklistRepository;
  final PresetRepository presetRepository;
  final TaskRepository taskRepository;
  final TeamTaskRepository teamTaskRepository;
  final RoleRepository roleRepository;
  final CategoryRepository categoryRepository;
  final EventItemRepository eventItemRepository;
  final UserSelectionRepository userSelectionRepository;
  final CalendarSyncBloc calendarSyncBloc;
  final TeamMember? preAuthenticatedUser;
  final bool revalidateRestoredSession;

  const MyApp({
    super.key,
    required this.teamRepository,
    required this.eventRepository,
    required this.assignmentRepository,
    required this.assignmentLabelRepository,
    required this.checklistRepository,
    required this.presetRepository,
    required this.taskRepository,
    required this.teamTaskRepository,
    required this.roleRepository,
    required this.categoryRepository,
    required this.eventItemRepository,
    required this.userSelectionRepository,
    required this.calendarSyncBloc,
    this.preAuthenticatedUser,
    this.revalidateRestoredSession = false,
  });

  @override
  Widget build(BuildContext context) {
    if (preAuthenticatedUser != null) {
      AuditContextService.instance.setCurrentUser(preAuthenticatedUser);
    }

    return MultiRepositoryProvider(
      providers: [
        RepositoryProvider.value(value: teamRepository),
        RepositoryProvider.value(value: eventRepository),
        RepositoryProvider.value(value: assignmentRepository),
        RepositoryProvider.value(value: assignmentLabelRepository),
        RepositoryProvider.value(value: checklistRepository),
        RepositoryProvider.value(value: presetRepository),
        RepositoryProvider.value(value: taskRepository),
        RepositoryProvider.value(value: teamTaskRepository),
        RepositoryProvider.value(value: roleRepository),
        RepositoryProvider.value(value: categoryRepository),
        RepositoryProvider.value(value: eventItemRepository),
        RepositoryProvider.value(value: userSelectionRepository),
      ],
      child: ListenableBuilder(
        listenable: EnvironmentService.instance,
        builder: (context, child) {
          final env = EnvironmentService.instance.isTestMode ? 'TEST' : 'PROD';
          _buildCounter++;
          developer.log(
            'MyApp build #$_buildCounter env=$env',
            name: 'Main',
          );

          return MultiBlocProvider(
            key: ValueKey(EnvironmentService.instance.isTestMode),
            providers: [
              // CalendarSyncBloc - already initialized
              BlocProvider.value(value: calendarSyncBloc),
              BlocProvider(
                create: (context) {
                  final teamBloc = TeamBloc(
                    context.read<TeamRepository>(),
                    context.read<AssignmentRepository>(),
                    calendarSyncBloc: context.read<CalendarSyncBloc>(),
                  );
                  if (preAuthenticatedUser != null) {
                    teamBloc.add(const LoadTeamMembers());
                  }
                  return teamBloc;
                },
              ),
              BlocProvider(
                create: (context) {
                  return EventBloc(
                    context.read<EventRepository>(),
                    context.read<AssignmentRepository>(),
                    calendarSyncBloc: context.read<CalendarSyncBloc>(),
                  );
                },
              ),
              BlocProvider(
                create: (context) {
                  return serviceLocator.createAssignmentBloc(
                    calendarSyncBloc: context.read<CalendarSyncBloc>(),
                  );
                },
              ),
              BlocProvider(
                create: (context) {
                  final userSelectionBloc =
                      serviceLocator.createUserSelectionBloc(
                    preAuthenticatedUser: preAuthenticatedUser,
                  );
                  if (revalidateRestoredSession) {
                    userSelectionBloc.add(const RevalidateRestoredSession());
                  }
                  return userSelectionBloc;
                },
              ),
              BlocProvider(
                create: (context) {
                  return ChecklistBloc(
                    repository: context.read<ChecklistRepository>(),
                    userSelectionBloc: context.read<UserSelectionBloc>(),
                  );
                },
              ),
              BlocProvider(
                create: (context) {
                  return PresetBloc(
                    repository: context.read<PresetRepository>(),
                    eventRepository: context.read<EventRepository>(),
                    userSelectionBloc: context.read<UserSelectionBloc>(),
                  );
                },
              ),
              // Subscribes only when the tasks screen opens (LoadTasks), so
              // members who never follow the link pay nothing for it.
              BlocProvider(
                create: (context) {
                  return TaskBloc(
                    repository: context.read<TaskRepository>(),
                    // A save that never came back through the stream means
                    // the live connection is stuck: reopen it.
                    onStaleStream: (reason) =>
                        unawaited(_firestoreReconnect.reconnect(reason)),
                  );
                },
              ),
              // Team tasks ("משימות"). Subscribes when the screen or the
              // member shell first needs it (TeamTasksSubscribe).
              BlocProvider(
                create: (context) => TeamTaskBloc(
                  repository: context.read<TeamTaskRepository>(),
                ),
              ),
              BlocProvider(
                create: (context) {
                  final roleBloc = RoleBloc(context.read<RoleRepository>());
                  if (preAuthenticatedUser != null) {
                    roleBloc.add(const LoadRoles());
                  }
                  return roleBloc;
                },
              ),
              BlocProvider(
                create: (context) {
                  final categoryBloc = CategoryBloc(
                    context.read<CategoryRepository>(),
                  );
                  if (preAuthenticatedUser != null) {
                    categoryBloc.add(const LoadCategories());
                  }
                  return categoryBloc;
                },
              ),
              BlocProvider(
                create: (context) {
                  final eventItemBloc = EventItemBloc(
                    context.read<EventItemRepository>(),
                  );
                  if (preAuthenticatedUser != null) {
                    eventItemBloc.add(const LoadEventItems());
                  }
                  return eventItemBloc;
                },
              ),
            ],
            child: Builder(
              builder: (context) {
                final userSelectionBloc = context.read<UserSelectionBloc>();
                final userSelectionRepository =
                    context.read<UserSelectionRepository>();
                final teamBloc = context.read<TeamBloc>();
                final roleBloc = context.read<RoleBloc>();
                final categoryBloc = context.read<CategoryBloc>();
                final eventItemBloc = context.read<EventItemBloc>();

                return MultiBlocListener(
                  listeners: [
                    // Always-on: keep audit context fresh on every auth emission +
                    // handle sign-out (clear audit context + clear team state).
                    BlocListener<UserSelectionBloc, UserSelectionState>(
                      listener: (context, state) {
                        if (state is UserAuthenticated) {
                          AuditContextService.instance
                              .setCurrentUser(state.user);
                        } else if (state is UserSignedOut) {
                          AuditContextService.instance.clear();
                          teamBloc.add(const ClearTeamState());
                          // TODO: Add similar clear events for EventBloc and AssignmentBloc
                        }
                      },
                    ),
                    // Gated: (re)load reference data only on first authentication
                    // or when identity/access changes. Avoids redundant reloads on
                    // unrelated UserAuthenticated re-emissions (e.g. self-edit of
                    // name/phone/email).
                    BlocListener<UserSelectionBloc, UserSelectionState>(
                      listenWhen: (prev, curr) {
                        if (curr is! UserAuthenticated) return false;
                        // First authentication.
                        if (prev is! UserAuthenticated) return true;
                        // Both authenticated: reload only if identity or access
                        // changed.
                        return curr.user.id != prev.user.id ||
                            curr.user.isAdmin != prev.user.isAdmin ||
                            curr.user.canAccessSummaryScreen !=
                                prev.user.canAccessSummaryScreen ||
                            curr.user.canAccessShamapExport !=
                                prev.user.canAccessShamapExport ||
                            curr.user.canAccessConstraintsExamining !=
                                prev.user.canAccessConstraintsExamining ||
                            curr.user.canAccessAttendance !=
                                prev.user.canAccessAttendance;
                      },
                      listener: (context, state) {
                        if (state is UserAuthenticated) {
                          // Notifications: re-subscribe quietly when this
                          // browser already allows them (the in-app refresh
                          // drops the subscription) and move the device to
                          // the member now signed in.
                          PushNotificationService.instance.syncSilently(
                            canReceive:
                                canGetTeamTaskNotifications(state.user),
                          );
                          teamBloc.add(const LoadTeamMembers());
                          roleBloc.add(const LoadRoles());
                          categoryBloc.add(const LoadCategories());
                          eventItemBloc.add(const LoadEventItems());
                        }
                      },
                    ),
                  ],
                  child: VersionBlockingOverlay(
                    child: OfflineBlockingOverlay(
                      child: MaterialApp.router(
                        title: 'שבצק - ניהול צוות',
                        theme: AppTheme.lightTheme,
                        debugShowCheckedModeBanner: false,
                        builder: (context, child) => KeepFocusedFieldVisible(
                          // The version's feature stories, after the
                          // in-app refresh (feature_stories_gate.dart).
                          child: FeatureStoriesGate(
                            currentUser: () =>
                                switch (context.read<UserSelectionBloc>().state) {
                              UserAuthenticated(:final user) => user,
                              _ => null,
                            },
                            userChanges: context.read<UserSelectionBloc>().stream,
                            queryStories: Uri.base.queryParameters['stories'],
                            child: child ?? const SizedBox.shrink(),
                          ),
                        ),
                        routerConfig: AppRouter.router(
                          userSelectionBloc: userSelectionBloc,
                          userSelectionRepository: userSelectionRepository,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// Initialize CalendarSyncBloc with a pre-fetched config
void _initializeCalendarBlocWithConfig(
  CalendarSyncBloc bloc,
  Map<String, String?> config,
) {
  try {
    if (config['calendarId'] != null) {
      bloc.add(InitializeCalendarSync(
        calendarId: config['calendarId']!,
      ));
    } else {
      bloc.add(const InitializeCalendarSync(
        calendarId: null,
      ));
    }
  } catch (e) {
    developer.log(
      'main.dart: Failed to initialize CalendarSyncBloc: $e',
      name: 'Main',
      error: e,
    );
  }
}

/// Fetch Calendar config from backend.
Future<Map<String, String?>?> _fetchCalendarConfigFromBackend() async {
  try {
    final response = await BackendApiService().getCalendarConfig();
    return {
      'calendarId': response['calendarId'] as String?,
    };
  } catch (e) {
    developer.log(
      'main.dart: Failed to fetch Calendar config from backend: $e',
      name: 'Main',
      error: e,
    );
    return null;
  }
}

/// Remove legacy cached config keys from browser storage.
Future<void> _clearLegacyConfigCacheKeys() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.remove('drive_config'),
      prefs.remove('calendar_config'),
      prefs.remove('test_drive_config'),
      prefs.remove('test_calendar_config'),
    ]);

    if (kIsWeb) {
      // Explicit cleanup of raw browser keys (SharedPreferences web prefix: "flutter.").
      WebHelper.removeLocalStorageItem('flutter.drive_config');
      WebHelper.removeLocalStorageItem('flutter.calendar_config');
      WebHelper.removeLocalStorageItem('flutter.test_drive_config');
      WebHelper.removeLocalStorageItem('flutter.test_calendar_config');
    }
  } catch (e) {
    developer.log(
      'main.dart: Failed to clear legacy config cache keys: $e',
      name: 'Main',
      error: e,
    );
  }
}

/// Loading screen shown during app initialization
/// Sizes match the HTML splash screen in index.html for seamless transition
class LoadingApp extends StatelessWidget {
  const LoadingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: navigatorKey, // Global navigator key for snackbars
      title: 'שבצק - ניהול צוות',
      theme: AppTheme.lightTheme,
      debugShowCheckedModeBanner: false,
      home: const _LoadingScreen(),
    );
  }
}

class _LoadingScreen extends StatelessWidget {
  const _LoadingScreen();

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;

    // Match HTML splash screen responsive breakpoints exactly
    final double iconSize;
    final double iconContainerSize;
    final double iconBorderRadius;
    final double titleFontSize;
    final double subtitleFontSize;
    final double loadingTextFontSize;
    final double spinnerSize;
    final double iconMarginBottom;
    final double subtitleMarginBottom;
    final double spinnerMarginBottom;

    if (screenWidth <= 360) {
      // Small mobile phones
      iconContainerSize = 70;
      iconSize = 35;
      iconBorderRadius = 14;
      iconMarginBottom = 20;
      titleFontSize = 20;
      subtitleFontSize = 13;
      subtitleMarginBottom = 28;
      spinnerSize = 28;
      spinnerMarginBottom = 12;
      loadingTextFontSize = 13;
    } else if (screenWidth <= 480) {
      // Mobile phones
      iconContainerSize = 80;
      iconSize = 40;
      iconBorderRadius = 14;
      iconMarginBottom = 20;
      titleFontSize = 24;
      subtitleFontSize = 14;
      subtitleMarginBottom = 28;
      spinnerSize = 28;
      spinnerMarginBottom = 12;
      loadingTextFontSize = 13;
    } else if (screenWidth <= 768) {
      // Tablets / large phones
      iconContainerSize = 100;
      iconSize = 50;
      iconBorderRadius = 16;
      iconMarginBottom = 24;
      titleFontSize = 28;
      subtitleFontSize = 16;
      subtitleMarginBottom = 36;
      spinnerSize = 32;
      spinnerMarginBottom = 14;
      loadingTextFontSize = 14;
    } else {
      // Desktop / large screens
      iconContainerSize = 120;
      iconSize = 60;
      iconBorderRadius = 20;
      iconMarginBottom = 32;
      titleFontSize = 32;
      subtitleFontSize = 18;
      subtitleMarginBottom = 48;
      spinnerSize = 36;
      spinnerMarginBottom = 16;
      loadingTextFontSize = 16;
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // App Logo/Icon
              Container(
                width: iconContainerSize,
                height: iconContainerSize,
                decoration: BoxDecoration(
                  color: Colors.blue[50],
                  borderRadius: BorderRadius.circular(iconBorderRadius),
                ),
                child: Icon(
                  Icons.group,
                  size: iconSize,
                  color: Colors.blue[600],
                ),
              ),
              SizedBox(height: iconMarginBottom),
              // App Name
              Text(
                'שבצק',
                style: TextStyle(
                  fontSize: titleFontSize,
                  fontWeight: FontWeight.bold,
                  color: Colors.black87,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'מערכת ניהול צוות',
                style: TextStyle(
                  fontSize: subtitleFontSize,
                  color: Colors.grey,
                ),
              ),
              SizedBox(height: subtitleMarginBottom),
              // Loading Indicator
              SizedBox(
                width: spinnerSize,
                height: spinnerSize,
                child: CircularProgressIndicator(
                  strokeWidth: screenWidth <= 480 ? 2.5 : 3.0,
                ),
              ),
              SizedBox(height: spinnerMarginBottom),
              Text(
                'טוען...',
                style: TextStyle(
                  fontSize: loadingTextFontSize,
                  color: Colors.grey,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Error screen shown if initialization fails
class ErrorApp extends StatelessWidget {
  final String error;

  const ErrorApp({super.key, required this.error});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: navigatorKey, // Global navigator key for snackbars
      title: 'שבצק - ניהול צוות',
      theme: AppTheme.lightTheme,
      debugShowCheckedModeBanner: false,
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          backgroundColor: Colors.white,
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.error_outline,
                    size: 80,
                    color: Colors.red,
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    'שגיאה בטעינת האפליקציה',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Colors.red,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    error,
                    style: const TextStyle(
                      fontSize: 14,
                      color: Colors.grey,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 32),
                  ElevatedButton(
                    onPressed: () => main(),
                    child: const Text('נסה שוב'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
