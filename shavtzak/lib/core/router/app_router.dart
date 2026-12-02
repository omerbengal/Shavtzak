import 'dart:async';
import 'dart:developer' as developer;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../debug/debug_route_observer.dart';
import '../services/environment_service.dart';
import '../../presentation/bloc/user_selection/user_selection_bloc.dart';
import '../../presentation/bloc/user_selection/user_selection_state.dart';
import '../../presentation/widgets/swipeable_page_view.dart';
import '../../presentation/screens/whoami/whoami_screen.dart';
import '../../presentation/screens/user/user_navigation_shell.dart';
import '../../presentation/screens/user/constraints_screen.dart';
import '../../presentation/screens/user/user_assignments_screen.dart';
import '../../presentation/screens/user/checklist_link_screen.dart';
import '../../presentation/screens/admin/admin_choice_screen.dart';
import '../../presentation/screens/team/team_list_screen.dart';
import '../../presentation/screens/event/event_list_screen.dart';
import '../../presentation/screens/assignment/assignment_list_screen.dart';
import '../../presentation/screens/summary/summary_screen.dart';
import '../../presentation/screens/task/event_tasks_screen.dart';
import '../../presentation/screens/task/edit/event_edit_screen.dart';
import '../../presentation/screens/task/tasks_place.dart';
import '../../presentation/screens/task/tasks_screen.dart';
import '../../presentation/screens/team_task/team_tasks_place.dart';
import '../../presentation/screens/team_task/team_tasks_screen.dart';
import '../../presentation/screens/db/db_preview_screen.dart';
import '../../presentation/screens/privacy_policy/privacy_policy_screen.dart';
import '../../presentation/screens/terms_of_service/terms_of_service_screen.dart';
import '../../../data/repositories/user_selection_repository.dart';
import '../../domain/entities/team_member.dart';
import '../../presentation/screens/attendance/attendance_event_screen.dart';
import '../../presentation/screens/attendance/attendance_events_screen.dart';
import '../../presentation/screens/shamap/shamap_changes_screen.dart';

/// Global navigator key for showing snackbars from outside widget tree
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// Application router configuration using go_router with authentication
class AppRouter {
  static GoRouter? _instance;
  static UserSelectionBloc? _userSelectionBloc;
  static UserSelectionRepository? _userSelectionRepository;

  /// Capture the initial URL hash BEFORE any Flutter code runs
  /// This is set by main.dart at the very start
  static String? capturedInitialHash;

  /// The link the app was opened on, kept until the member is signed in:
  /// the checklist (`/tasks`) or a דו יומי event's tasks screen
  /// (`/du-yomi/<eventId>`, also the members' `/user/du-yomi/<eventId>`),
  /// or a team task a notification opens (`/team-tasks?task=<id>`).
  ///
  /// The checklist is reachable only by link, and an event's link is sent to
  /// the team. Without this, a member who follows the link while signed out
  /// is sent to "מי את/ה?" and from there to their home, and the link is
  /// lost.
  static String? _pendingDeepLink;

  /// The route to restore after sign-in when [initialHash] is a link worth
  /// keeping ([_tasksLink]: the checklist or a דו יומי event, in either
  /// environment), otherwise null.
  ///
  /// "מי את/ה?" carries the link along as `?next=` ([whoamiRoute]), so a
  /// reload of the sign-in screen still has it: a phone browser that reloads
  /// the tab, or Telegram's "open in browser", starts again from the address
  /// shown, which by then is the sign-in screen.
  static String? pendingTasksLinkFor(String? initialHash) {
    if (initialHash == null) return null;
    var path =
        initialHash.startsWith('#') ? initialHash.substring(1) : initialHash;
    var query = '';
    final queryStart = path.indexOf('?');
    if (queryStart >= 0) {
      query = path.substring(queryStart + 1);
      path = path.substring(0, queryStart);
    }
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (_whoamiPath.hasMatch(path)) {
      final String? next;
      try {
        next = Uri.splitQueryString(query)['next'];
      } on FormatException {
        return null;
      } on ArgumentError {
        // A broken %-escape ("Truncated URI").
        return null;
      }
      return next == null ? null : _linkAt(next);
    }
    return _linkAt(query.isEmpty ? path : '$path?$query');
  }

  /// [route] as a link worth keeping, or null: the path of a [_tasksLink],
  /// or a [_teamTasksLink] with only its `task` (a plain id) kept.
  static String? _linkAt(String route) {
    var path = route;
    var query = '';
    final queryStart = route.indexOf('?');
    if (queryStart >= 0) {
      query = route.substring(queryStart + 1);
      path = route.substring(0, queryStart);
    }
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (_tasksLink.hasMatch(path)) return path;
    if (!_teamTasksLink.hasMatch(path)) return null;
    String? task;
    try {
      task = Uri.splitQueryString(query)['task'];
    } on FormatException {
      task = null;
    } on ArgumentError {
      task = null;
    }
    if (task == null || !_taskId.hasMatch(task)) return path;
    return '$path?task=$task';
  }

  // The team tasks screen (the admins' or the members' tab), where a "שובצת
  // למשימה" notification opens a task (`?task=<id>`), in either environment.
  static final RegExp _teamTasksLink = RegExp(r'^(/test)?(/user)?/team-tasks$');
  static final RegExp _taskId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  static final RegExp _whoamiPath = RegExp(r'^(/test)?/whoami$');

  /// "מי את/ה?" in [envPrefix]'s environment, carrying the pending link (if
  /// any) as `?next=` so it survives a reload of the sign-in screen.
  static String whoamiRoute(String envPrefix) {
    final pending = _pendingDeepLink;
    if (pending == null) return '$envPrefix/whoami';
    return '$envPrefix/whoami?next=${Uri.encodeComponent(pending)}';
  }

  // The checklist, or one דו יומי event (its tasks screen or its editing
  // screen) on the admins' screen or the members' tab, in either environment.
  static final RegExp _tasksLink = RegExp(
    r'^(/test)?(/tasks|(/user)?/du-yomi/[^/]+(/edit)?)$',
  );

  /// Remember [route] when it is a link worth keeping ([_tasksLink]). Called whenever a visitor who
  /// is not signed in is turned away from a route, which also covers a tab
  /// where the app is already loaded: there the link arrives as a hash change
  /// and never passes through [capturedInitialHash].
  static void rememberTasksLink(String route) {
    final link = pendingTasksLinkFor(route);
    if (link != null) _pendingDeepLink = link;
  }

  /// Where a freshly authenticated member should land: the pending link
  /// if there is one, otherwise [home]. The link is used once.
  static String postAuthDestination(String home) {
    final pending = _pendingDeepLink;
    if (pending == null) return home;
    _pendingDeepLink = null;
    return pending;
  }

  /// Drop the pending link once the member is on it, so a later
  /// sign-out and sign-in goes home as usual.
  static void clearPendingDeepLinkIfArrived(String route) {
    final pending = _pendingDeepLink;
    if (pending != null && _linkAt(route) == pending) _pendingDeepLink = null;
  }

  /// A signed-in member's home, without the environment prefix.
  static String homeFor(TeamMember user) {
    if (user.isAdmin) return '/admin';
    if (user.canAccessSummaryScreen ||
        user.canAccessShamapExport ||
        user.canAccessConstraintsExamining ||
        user.canAccessAttendance) {
      return '/choice';
    }
    return '/user/assignments';
  }

  @visibleForTesting
  static void debugSetPendingDeepLink(String? link) => _pendingDeepLink = link;

  /// Helper function to check if a path is in test environment
  static bool _isTestPath(String path) {
    return path.startsWith('/test/') || path == '/test';
  }

  /// Helper function to strip test prefix from path
  static String _stripTestPrefix(String path) {
    if (path.startsWith('/test')) {
      return path.substring(5); // Remove '/test' prefix
    }
    return path;
  }

  /// Helper function to get environment prefix based on path
  static String _getEnvPrefix(String path) {
    return _isTestPath(path) ? '/test' : '';
  }

  static StreamSubscription? _blocSubscription;
  static String? _lastAuthSignature;

  /// Get the router singleton instance
  static GoRouter router(
      {UserSelectionBloc? userSelectionBloc,
      required UserSelectionRepository userSelectionRepository}) {
    developer.log(
        '[DB-DEBUG] router() called - capturedInitialHash: "$capturedInitialHash"',
        name: 'DB');

    _userSelectionBloc = userSelectionBloc;
    _userSelectionRepository = userSelectionRepository;
    if (_instance == null) {
      _pendingDeepLink = pendingTasksLinkFor(capturedInitialHash);
    }
    _instance ??= _createRouter(userSelectionRepository);

    // If /db was captured in initial URL, navigate there after first frame
    if (capturedInitialHash != null && capturedInitialHash!.contains('/db')) {
      developer.log('[DB-DEBUG] /db found in hash, will navigate after frame',
          name: 'DB');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_instance != null) {
          final currentPath =
              _instance!.routeInformationProvider.value.uri.path;
          developer.log(
              '[DB-DEBUG] PostFrameCallback - currentPath: "$currentPath"',
              name: 'DB');
          if (currentPath != '/db' && currentPath != '/test/db') {
            final envPath =
                capturedInitialHash!.contains('/test/') ? '/test/db' : '/db';
            developer.log('[DB-DEBUG] Navigating to: "$envPath"', name: 'DB');

            // Update environment service BEFORE navigation
            EnvironmentService.instance.updateFromPath(envPath);
            developer.log(
                '[DB-DEBUG] EnvironmentService.isTestMode after update: ${EnvironmentService.instance.isTestMode}',
                name: 'DB');
            developer.log(
                '[DB-DEBUG] EnvironmentService.collectionPrefix: "${EnvironmentService.instance.collectionPrefix}"',
                name: 'DB');

            _instance!.go(envPath);
            capturedInitialHash = null; // Clear after use
          }
        }
      });
    }

    // If /privacy-policy was captured in initial URL, navigate there after first frame
    if (capturedInitialHash != null &&
        capturedInitialHash!.contains('/privacy-policy')) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_instance != null) {
          final currentPath =
              _instance!.routeInformationProvider.value.uri.path;
          if (currentPath != '/privacy-policy' &&
              currentPath != '/test/privacy-policy') {
            final envPath = capturedInitialHash!.contains('/test/')
                ? '/test/privacy-policy'
                : '/privacy-policy';
            EnvironmentService.instance.updateFromPath(envPath);
            _instance!.go(envPath);
            capturedInitialHash = null; // Clear after use
          }
        }
      });
    }

    // If /terms-of-service was captured in initial URL, navigate there after first frame
    if (capturedInitialHash != null &&
        capturedInitialHash!.contains('/terms-of-service')) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_instance != null) {
          final currentPath =
              _instance!.routeInformationProvider.value.uri.path;
          if (currentPath != '/terms-of-service' &&
              currentPath != '/test/terms-of-service') {
            final envPath = capturedInitialHash!.contains('/test/')
                ? '/test/terms-of-service'
                : '/terms-of-service';
            EnvironmentService.instance.updateFromPath(envPath);
            _instance!.go(envPath);
            capturedInitialHash = null; // Clear after use
          }
        }
      });
    }

    // Cancel previous subscription to prevent multiple listeners
    _blocSubscription?.cancel();

    // Listen to BLoC state changes and trigger navigation when authenticated or signed out
    _blocSubscription = _userSelectionBloc?.stream.listen((state) {
      if (_instance != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final currentRoute =
              _instance!.routeInformationProvider.value.uri.path;
          final strippedRoute = _stripTestPrefix(currentRoute);
          developer.log(
            'bloc stream state=${state.runtimeType} currentRoute="$currentRoute"',
            name: 'AppRouter',
          );

          // /db route is unauthenticated - never redirect away from it
          if (strippedRoute.startsWith('/db')) {
            return;
          }

          // /privacy-policy route is unauthenticated - never redirect away from it
          if (strippedRoute.startsWith('/privacy-policy')) {
            return;
          }

          // /terms-of-service route is unauthenticated - never redirect away from it
          if (strippedRoute.startsWith('/terms-of-service')) {
            return;
          }

          final envPrefix = _getEnvPrefix(currentRoute);

          String currentSignature;
          if (state is UserAuthenticated) {
            currentSignature =
                'auth:${state.user.id}:${state.isAdmin}:${state.user.canAccessSummaryScreen}:${state.user.canAccessShamapExport}:${state.user.canAccessConstraintsExamining}:${state.user.canAccessAttendance}';
          } else if (state is UserSignedOut) {
            currentSignature = 'signed_out';
          } else {
            currentSignature = state.runtimeType.toString();
          }

          final isNavRelevantRoute = strippedRoute.startsWith('/whoami') ||
              strippedRoute.isEmpty ||
              strippedRoute == '/';
          final shouldSkip = _lastAuthSignature == currentSignature &&
              !isNavRelevantRoute &&
              state is UserAuthenticated;
          if (shouldSkip) {
            developer.log(
              'skip stream handling for non-nav auth update signature="$currentSignature" route="$currentRoute"',
              name: 'AppRouter',
            );
            return;
          }
          _lastAuthSignature = currentSignature;

          // Update environment service based on current path
          EnvironmentService.instance.updateFromPath(currentRoute);

          if (state is UserAuthenticated) {
            // User became authenticated, navigate to appropriate home
            if (strippedRoute.startsWith('/whoami') ||
                strippedRoute.isEmpty ||
                strippedRoute == '/') {
              developer.log(
                'authenticated on whoami/root, redirecting to home',
                name: 'AppRouter',
              );
              final String home;
              if (state.isAdmin) {
                home = '$envPrefix/admin';
              } else if (state.user.canAccessSummaryScreen ||
                  state.user.canAccessShamapExport ||
                  state.user.canAccessConstraintsExamining ||
                  state.user.canAccessAttendance) {
                home = '$envPrefix/choice';
              } else {
                home = '$envPrefix/user/assignments';
              }
              _instance?.go(postAuthDestination(home));
            }
          } else if (state is UserSignedOut) {
            // User signed out, go to whoami
            if (!strippedRoute.startsWith('/whoami')) {
              developer.log(
                'signed out, redirecting to whoami',
                name: 'AppRouter',
              );
              _instance?.go(whoamiRoute(envPrefix));
            }
          }
        });
      }
    });

    return _instance!;
  }

  /// Create the router instance
  static GoRouter _createRouter(
      UserSelectionRepository userSelectionRepository) {
    // IMPORTANT: Always use '/' as initialLocation to avoid early navigation errors
    // We'll manually navigate to the correct route (like /db) after the router is built
    const String initialLocation = '/';

    return GoRouter(
      // Start at root to avoid "route not found" errors during initialization
      initialLocation: initialLocation,

      // Set the global navigator key
      navigatorKey: navigatorKey,

      // Reset debug buffer on every navigation
      observers: [DebugRouteObserver()],

      // Redirect based on authentication state
      redirect: (context, state) {
        final currentRoute = state.uri.path;
        final strippedRoute = _stripTestPrefix(currentRoute);

        // /db route is unauthenticated - bypass ALL checks
        if (strippedRoute == '/db' || strippedRoute.startsWith('/db')) {
          return null;
        }

        // /privacy-policy route is unauthenticated - bypass ALL checks
        if (strippedRoute == '/privacy-policy' ||
            strippedRoute.startsWith('/privacy-policy')) {
          return null;
        }

        // /terms-of-service route is unauthenticated - bypass ALL checks
        if (strippedRoute == '/terms-of-service' ||
            strippedRoute.startsWith('/terms-of-service')) {
          return null;
        }

        // Update environment service based on current path
        EnvironmentService.instance.updateFromPath(currentRoute);
        final envPrefix = _getEnvPrefix(currentRoute);

        // Handle empty path (root URL)
        if (currentRoute.isEmpty || currentRoute == '/') {
          // Check if we should be in test environment based on captured initial hash
          final isTestFromHash = capturedInitialHash != null &&
              capturedInitialHash!.contains('/test/');
          final envPrefix = isTestFromHash ? '/test' : '';

          // Check for pre-authenticated user BEFORE deciding on whoami
          if (_userSelectionBloc != null) {
            final currentState = _userSelectionBloc!.state;
            if (currentState is UserAuthenticated) {
              if (currentState.isAdmin) {
                return postAuthDestination('$envPrefix/admin');
              } else if (currentState.user.canAccessSummaryScreen ||
                  currentState.user.canAccessShamapExport ||
                  currentState.user.canAccessConstraintsExamining ||
                  currentState.user.canAccessAttendance) {
                return postAuthDestination('$envPrefix/choice');
              } else {
                return postAuthDestination('$envPrefix/user/assignments');
              }
            }
          }

          return whoamiRoute(envPrefix);
        }

        if (_userSelectionBloc == null || _userSelectionRepository == null) {
          return whoamiRoute(envPrefix);
        }

        final currentState = _userSelectionBloc!.state;

        if (currentRoute.startsWith('/user') ||
            currentRoute.startsWith('/test/user')) {
          developer.log(
            'redirect check route="$currentRoute" authState=${currentState.runtimeType}',
            name: 'AppRouter',
          );
        }

        // Handle authentication redirects
        if (currentState is UserSignedOut) {
          if (!strippedRoute.startsWith('/whoami')) {
            rememberTasksLink(state.uri.toString());
            return whoamiRoute(envPrefix);
          }
        } else if (currentState is UserAuthenticated) {
          clearPendingDeepLinkIfArrived(state.uri.toString());
          // The team tasks screen is the admins'; anyone else has the tab,
          // with the query kept (`?task=<id>`, a notification's task).
          final teamTasksTarget =
              teamTasksRedirect(strippedRoute, currentState.user);
          if (teamTasksTarget != null) {
            final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
            return '$envPrefix$teamTasksTarget$query';
          }
          if (currentState.isAdmin) {
            if (strippedRoute.startsWith('/whoami')) {
              return postAuthDestination('$envPrefix/admin');
            }
          } else {
            if (strippedRoute.startsWith('/whoami')) {
              if (currentState.user.canAccessSummaryScreen ||
                  currentState.user.canAccessShamapExport ||
                  currentState.user.canAccessConstraintsExamining ||
                  currentState.user.canAccessAttendance) {
                return postAuthDestination('$envPrefix/choice');
              }
              return postAuthDestination('$envPrefix/user/assignments');
            }
            if (strippedRoute.startsWith('/admin')) {
              return '$envPrefix/user/assignments';
            }
            // The admins' own דו יומי screen: members have the tab.
            if (strippedRoute.startsWith(TasksPlace.standalone.path)) {
              return '$envPrefix/user$strippedRoute';
            }
            if (strippedRoute.startsWith('/attendance') &&
                !currentState.user.canAccessAttendance) {
              return '$envPrefix/user/assignments';
            }
            if (strippedRoute.startsWith('/shamap') &&
                !currentState.user.canAccessShamapExport) {
              return '$envPrefix/user/assignments';
            }
            if (strippedRoute.startsWith('/summary')) {
              if (!currentState.user.canAccessSummaryScreen) {
                return '$envPrefix/user/assignments';
              }
            }
            if (strippedRoute.startsWith('/choice')) {
              final canAccessChoice =
                  currentState.user.canAccessSummaryScreen ||
                      currentState.user.canAccessShamapExport ||
                      currentState.user.canAccessConstraintsExamining ||
                      currentState.user.canAccessAttendance;
              if (!canAccessChoice) {
                return '$envPrefix/user/assignments';
              }
            }
          }
        } else {
          if (!strippedRoute.startsWith('/whoami')) {
            developer.log(
              'unauthenticated, redirecting to whoami from "$currentRoute"',
              name: 'AppRouter',
            );
            rememberTasksLink(state.uri.toString());
            return whoamiRoute(envPrefix);
          }
        }

        return null;
      },

      routes: [
        // Authentication route - whoami screen
        GoRoute(
          path: '/whoami',
          pageBuilder: (context, state) => const NoTransitionPage(
            child: WhoamiScreen(key: ValueKey('whoami_prod')),
          ),
        ),

        // DB Preview route - hidden, unauthenticated diagnostic screen
        GoRoute(
          path: '/db',
          pageBuilder: (context, state) => const NoTransitionPage(
            child: DbPreviewScreen(key: ValueKey('db_prod')),
          ),
        ),

        // Privacy Policy route - public, unauthenticated
        GoRoute(
          path: '/privacy-policy',
          pageBuilder: (context, state) => const NoTransitionPage(
            child: PrivacyPolicyScreen(key: ValueKey('privacy_policy_prod')),
          ),
        ),

        // Terms of Service route - public, unauthenticated
        GoRoute(
          path: '/terms-of-service',
          pageBuilder: (context, state) => const NoTransitionPage(
            child: TermsOfServiceScreen(key: ValueKey('terms_of_service_prod')),
          ),
        ),

        // Summary screen - isolated admin screen
        GoRoute(
          path: '/summary',
          pageBuilder: (context, state) => const NoTransitionPage(
            child: SummaryScreen(key: ValueKey('summary_prod')),
          ),
        ),

        // Event attendance ("נוכחות באירועים"): admins and "גישה למסך נוכחות".
        ..._attendanceRoutes('', 'prod'),

        // "שינויים לשמ\"פ": members with the שמ"פ access switch.
        GoRoute(
          path: '/shamap',
          pageBuilder: (context, state) => const NoTransitionPage(
              child: ShamapChangesScreen(key: ValueKey('shamap_prod'))),
        ),

        // Choice route for non-admin users with extra access flags
        GoRoute(
          path: '/choice',
          pageBuilder: (context, state) => const NoTransitionPage(
            child: AdminChoiceScreen(key: ValueKey('choice_prod')),
          ),
        ),

        // Checklist - link-only, open to every authenticated member.
        GoRoute(
          path: '/tasks',
          pageBuilder: (context, state) => const NoTransitionPage(
            child: ChecklistLinkScreen(key: ValueKey('checklist_link_prod')),
          ),
        ),

        // The admins' own דו יומי screen, opened from the admin home.
        _tasksRoute('/du-yomi', TasksPlace.standalone, 'prod'),

        // The admins' team tasks screen ("משימות"), opened from the admin home.
        _teamTasksRoute('/team-tasks', TeamTasksPlace.standalone, 'prod'),

        // Admin routes shell - uses existing SwipeablePageView
        StatefulShellRoute.indexedStack(
          builder: (context, state, navigationShell) {
            final canAccessAdminShell =
                context.select<UserSelectionBloc, bool>((bloc) {
              final blocState = bloc.state;
              return blocState is UserAuthenticated && blocState.isAdmin;
            });
            if (!canAccessAdminShell) {
              return const Scaffold(
                body: Center(child: Text('גישה לא מורשית - דרוש הרשאות מנהל')),
              );
            }
            return SwipeablePageView(navigationShell: navigationShell);
          },
          branches: [
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/admin',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: AdminChoiceScreen(
                          key: ValueKey('admin_choice_prod'))))
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/admin/team-members',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child:
                          TeamListScreen(key: ValueKey('team_members_prod'))))
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/admin/events',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: EventListScreen(key: ValueKey('events_prod'))))
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/admin/assignments',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: AssignmentListScreen(
                          key: ValueKey('assignments_prod'))))
            ]),
          ],
        ),

        // User routes shell
        StatefulShellRoute.indexedStack(
          builder: (context, state, navigationShell) {
            final isAuthenticated = context.select<UserSelectionBloc, bool>(
                (bloc) => bloc.state is UserAuthenticated);
            if (!isAuthenticated) {
              developer.log(
                'user shell builder unauthenticated at route="${state.uri.path}"',
                name: 'AppRouter',
              );
              return const Scaffold(
                  body: Center(child: Text('גישה לא מורשית - דרוש אימות')));
            }
            return UserNavigationShell(navigationShell: navigationShell);
          },
          branches: [
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/user/assignments',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: UserAssignmentsScreen(
                          key: ValueKey('user_assignments_prod'))))
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/user/constraints',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: ConstraintsScreen(
                          key: ValueKey('user_constraints_prod'))))
            ]),
            StatefulShellBranch(routes: [
              _tasksRoute('/user/du-yomi', TasksPlace.tab, 'prod'),
            ]),
            // Shown in the bar only to a member who owns a task or manages
            // tasks (UserNavigationShell).
            StatefulShellBranch(routes: [
              _teamTasksRoute('/user/team-tasks', TeamTasksPlace.tab, 'prod'),
            ]),
          ],
        ),

        // ========== TEST ENVIRONMENT ROUTES ==========

        GoRoute(
            path: '/test/whoami',
            pageBuilder: (context, state) => const NoTransitionPage(
                child: WhoamiScreen(key: ValueKey('whoami_test')))),
        GoRoute(
            path: '/test/db',
            pageBuilder: (context, state) => const NoTransitionPage(
                child: DbPreviewScreen(key: ValueKey('db_test')))),
        GoRoute(
            path: '/test/privacy-policy',
            pageBuilder: (context, state) => const NoTransitionPage(
                child:
                    PrivacyPolicyScreen(key: ValueKey('privacy_policy_test')))),
        GoRoute(
            path: '/test/terms-of-service',
            pageBuilder: (context, state) => const NoTransitionPage(
                child: TermsOfServiceScreen(
                    key: ValueKey('terms_of_service_test')))),
        GoRoute(
            path: '/test/summary',
            pageBuilder: (context, state) => const NoTransitionPage(
                child: SummaryScreen(key: ValueKey('summary_test')))),
        ..._attendanceRoutes('/test', 'test'),
        GoRoute(
            path: '/test/shamap',
            pageBuilder: (context, state) => const NoTransitionPage(
                child: ShamapChangesScreen(key: ValueKey('shamap_test')))),
        GoRoute(
            path: '/test/choice',
            pageBuilder: (context, state) => const NoTransitionPage(
                child: AdminChoiceScreen(key: ValueKey('choice_test')))),
        GoRoute(
            path: '/test/tasks',
            pageBuilder: (context, state) => const NoTransitionPage(
                child:
                    ChecklistLinkScreen(key: ValueKey('checklist_link_test')))),
        _tasksRoute('/test/du-yomi', TasksPlace.standalone, 'test'),
        _teamTasksRoute('/test/team-tasks', TeamTasksPlace.standalone, 'test'),

        StatefulShellRoute.indexedStack(
          builder: (context, state, navigationShell) {
            final canAccessAdminShell =
                context.select<UserSelectionBloc, bool>((bloc) {
              final blocState = bloc.state;
              return blocState is UserAuthenticated && blocState.isAdmin;
            });
            if (!canAccessAdminShell) {
              return const Scaffold(
                  body:
                      Center(child: Text('גישה לא מורשית - דרוש הרשאות מנהל')));
            }
            return SwipeablePageView(navigationShell: navigationShell);
          },
          branches: [
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/test/admin',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: AdminChoiceScreen(
                          key: ValueKey('admin_choice_test'))))
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/test/admin/team-members',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child:
                          TeamListScreen(key: ValueKey('team_members_test'))))
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/test/admin/events',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: EventListScreen(key: ValueKey('events_test'))))
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/test/admin/assignments',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: AssignmentListScreen(
                          key: ValueKey('assignments_test'))))
            ]),
          ],
        ),

        StatefulShellRoute.indexedStack(
          builder: (context, state, navigationShell) {
            final isAuthenticated = context.select<UserSelectionBloc, bool>(
                (bloc) => bloc.state is UserAuthenticated);
            if (!isAuthenticated) {
              developer.log(
                'test user shell builder unauthenticated at route="${state.uri.path}"',
                name: 'AppRouter',
              );
              return const Scaffold(
                  body: Center(child: Text('גישה לא מורשית - דרוש אימות')));
            }
            return UserNavigationShell(navigationShell: navigationShell);
          },
          branches: [
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/test/user/assignments',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: UserAssignmentsScreen(
                          key: ValueKey('user_assignments_test'))))
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/test/user/constraints',
                  pageBuilder: (context, state) => const NoTransitionPage(
                      child: ConstraintsScreen(
                          key: ValueKey('user_constraints_test'))))
            ]),
            StatefulShellBranch(routes: [
              _tasksRoute('/test/user/du-yomi', TasksPlace.tab, 'test'),
            ]),
            StatefulShellBranch(routes: [
              _teamTasksRoute('/test/user/team-tasks', TeamTasksPlace.tab, 'test'),
            ]),
          ],
        ),
      ],

      errorBuilder: (context, state) => const WhoamiScreen(),
    );
  }

  /// The attendance screens: today's events at `[prefix]/attendance`, one
  /// event's marking screen at `[prefix]/attendance/<eventId>`.
  static List<GoRoute> _attendanceRoutes(String prefix, String env) => [
        GoRoute(
          path: '$prefix/attendance',
          pageBuilder: (context, state) => NoTransitionPage(
            child: AttendanceEventsScreen(key: ValueKey('attendance_$env')),
          ),
        ),
        GoRoute(
          path: '$prefix/attendance/:eventId',
          pageBuilder: (context, state) {
            final eventId = state.pathParameters['eventId']!;
            return NoTransitionPage(
              child: AttendanceEventScreen(
                key: ValueKey('attendance_${env}_$eventId'),
                eventId: eventId,
              ),
            );
          },
        ),
      ];

  /// The team tasks screen at [path].
  static GoRoute _teamTasksRoute(String path, TeamTasksPlace place, String env) {
    return GoRoute(
      path: path,
      pageBuilder: (context, state) => NoTransitionPage(
        child: TeamTasksScreen(
          key: ValueKey('team_tasks_${place.name}_$env'),
          place: place,
          openTaskId: state.uri.queryParameters['task'],
        ),
      ),
    );
  }

  /// The list of דו יומי events at [path], with one event's screen on top of
  /// it at `[path]/<eventId>`.
  static GoRoute _tasksRoute(String path, TasksPlace place, String env) {
    return GoRoute(
      path: path,
      pageBuilder: (context, state) => NoTransitionPage(
        child: TasksScreen(
          key: ValueKey('tasks_${place.name}_$env'),
          place: place,
        ),
      ),
      routes: [
        GoRoute(
          path: ':eventId',
          pageBuilder: (context, state) {
            final eventId = state.pathParameters['eventId']!;
            return NoTransitionPage(
              child: EventTasksScreen(
                key: ValueKey('event_tasks_${place.name}_${env}_$eventId'),
                eventId: eventId,
                place: place,
              ),
            );
          },
          routes: [
            // The managers' editing screen of the event.
            GoRoute(
              path: 'edit',
              pageBuilder: (context, state) {
                final eventId = state.pathParameters['eventId']!;
                return NoTransitionPage(
                  child: EventEditScreen(
                    key: ValueKey('event_edit_${place.name}_${env}_$eventId'),
                    eventId: eventId,
                    place: place,
                  ),
                );
              },
            ),
          ],
        ),
      ],
    );
  }

  /// Reset router singleton
  static void reset() {
    _instance = null;
    _userSelectionBloc = null;
    _lastAuthSignature = null;
  }
}
