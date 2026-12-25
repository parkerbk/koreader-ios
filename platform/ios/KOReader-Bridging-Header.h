/* C APIs the Swift files in platform/ios use. */

#import <UIKit/UIKit.h>

#include <SDL3/SDL_events.h>

/* ios_filepicker.m */
UIWindow *ko_ios_main_window(void);
UIViewController *ko_ios_top_view_controller(void);

/* ios_tts.m */
void ko_tts_set_bar_covered(bool covered);

/* ios_menu.m */
bool ko_ios_menu_transitioning(void);
