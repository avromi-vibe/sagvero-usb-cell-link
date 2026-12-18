package app.usbcell.link.sharing;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.ActivityNotFoundException;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.*;
import android.os.*;
import android.view.*;
import android.widget.*;

public final class SharingActivity extends Activity {
    private static final int BACKGROUND=Color.rgb(11,18,24),SURFACE=Color.rgb(21,30,38),BORDER=Color.rgb(44,52,59);
    private static final int CHAMPAGNE=Color.rgb(230,195,154),TEXT=Color.rgb(245,241,234),MUTED=Color.rgb(175,178,179);
    private TextView status,stateLabel;
    private View statusDot;
    private final Handler handler=new Handler(Looper.getMainLooper());
    private final Runnable refresh=new Runnable() {
        @Override public void run() {
            String message=SharingService.status;status.setText(message);
            boolean stopped="Stopped".equals(message);
            boolean failed=message.startsWith("Could not")||message.startsWith("USB listener stopped");
            stateLabel.setText(failed?"Attention":stopped?"Stopped":"Sharing");
            int color=stopped?MUTED:CHAMPAGNE;stateLabel.setTextColor(color);
            GradientDrawable dot=new GradientDrawable();dot.setShape(GradientDrawable.OVAL);dot.setColor(color);statusDot.setBackground(dot);
            handler.postDelayed(this,1000);
        }
    };
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);getWindow().setStatusBarColor(BACKGROUND);getWindow().setNavigationBarColor(BACKGROUND);
        LinearLayout page=column();page.setPadding(dp(24),dp(28),dp(24),dp(24));
        ScrollView scroll=new ScrollView(this);scroll.setFillViewport(true);scroll.setBackgroundColor(BACKGROUND);scroll.addView(page);
        scroll.setOnApplyWindowInsetsListener((view,insets)->{
            page.setPadding(dp(24),dp(28)+insets.getSystemWindowInsetTop(),dp(24),dp(24)+insets.getSystemWindowInsetBottom());return insets;
        });

        LinearLayout heading=new LinearLayout(this);heading.setGravity(Gravity.CENTER_VERTICAL);
        ImageView mark=new ImageView(this);mark.setImageResource(getApplicationInfo().icon);mark.setContentDescription("Visit Sagvero website");
        mark.setFocusable(true);mark.setClickable(true);mark.setOnClickListener(v->openSagvero());
        heading.addView(mark,new LinearLayout.LayoutParams(dp(58),dp(58)));
        TextView title=text("USB Cell Link",28,TEXT);title.setTypeface(Typeface.create("serif",Typeface.NORMAL));
        LinearLayout.LayoutParams titleParams=new LinearLayout.LayoutParams(0,-2,1);titleParams.leftMargin=dp(16);heading.addView(title,titleParams);page.addView(heading);

        LinearLayout connection=card();connection.setPadding(dp(20),dp(20),dp(20),dp(22));
        LinearLayout cardHeading=new LinearLayout(this);cardHeading.setGravity(Gravity.CENTER_VERTICAL);
        cardHeading.addView(text("Connection",14,MUTED),new LinearLayout.LayoutParams(0,-2,1));
        statusDot=new View(this);LinearLayout.LayoutParams dotParams=new LinearLayout.LayoutParams(dp(6),dp(6));dotParams.rightMargin=dp(7);cardHeading.addView(statusDot,dotParams);
        stateLabel=text("Stopped",12,MUTED);cardHeading.addView(stateLabel);connection.addView(cardHeading);
        status=text(SharingService.status,20,TEXT);status.setPadding(0,dp(14),0,0);status.setLineSpacing(dp(4),1);connection.addView(status);
        LinearLayout.LayoutParams connectionParams=new LinearLayout.LayoutParams(-1,-2);connectionParams.topMargin=dp(30);connectionParams.bottomMargin=dp(20);page.addView(connection,connectionParams);

        LinearLayout actions=new LinearLayout(this);actions.setGravity(Gravity.CENTER_VERTICAL);
        Button start=button("Start sharing",android.R.drawable.ic_media_play,true);
        Button stop=button("Stop",android.R.drawable.ic_lock_power_off,false);
        LinearLayout.LayoutParams startParams=new LinearLayout.LayoutParams(0,dp(56),1.8f);startParams.rightMargin=dp(6);
        LinearLayout.LayoutParams stopParams=new LinearLayout.LayoutParams(0,dp(56),1);stopParams.leftMargin=dp(6);
        actions.addView(start,startParams);actions.addView(stop,stopParams);page.addView(actions);
        start.setOnClickListener(v->startSharing());stop.setOnClickListener(v->stopService(new Intent(this,SharingService.class)));

        LinearLayout setup=column();setup.setPadding(0,dp(32),0,0);
        TextView setupTitle=text("Getting started",18,TEXT);setupTitle.setTypeface(Typeface.DEFAULT,Typeface.BOLD);setup.addView(setupTitle);
        addStep(setup,"1","Enable mobile data and USB debugging.");
        addStep(setup,"2","Connect your phone to your PC by USB.");
        addStep(setup,"3","Start sharing, then connect in the Windows app. Allow the phone’s authorization request.");
        page.addView(setup);
        View divider=new View(this);divider.setBackgroundColor(BORDER);LinearLayout.LayoutParams dividerParams=new LinearLayout.LayoutParams(-1,dp(1));dividerParams.topMargin=dp(30);dividerParams.bottomMargin=dp(18);page.addView(divider,dividerParams);
        LinearLayout footer=new LinearLayout(this);footer.setGravity(Gravity.CENTER_VERTICAL);
        footer.addView(text("Created by Sagvero",12,MUTED),new LinearLayout.LayoutParams(0,-2,1));
        footer.addView(text("0.6.1",12,MUTED));page.addView(footer);
        setContentView(scroll);
    }
    private LinearLayout column(){LinearLayout layout=new LinearLayout(this);layout.setOrientation(LinearLayout.VERTICAL);return layout;}
    private LinearLayout card(){LinearLayout layout=column();layout.setBackground(shape(SURFACE,BORDER));return layout;}
    private void addStep(LinearLayout layout,String number,String label){
        LinearLayout row=new LinearLayout(this);row.setGravity(Gravity.TOP);row.setPadding(0,dp(20),0,0);
        TextView numeral=text(number,13,CHAMPAGNE);numeral.setGravity(Gravity.CENTER);numeral.setTypeface(Typeface.DEFAULT,Typeface.BOLD);numeral.setBackground(shape(SURFACE,BORDER));
        row.addView(numeral,new LinearLayout.LayoutParams(dp(28),dp(28)));
        TextView body=text(label,15,MUTED);body.setLineSpacing(dp(3),1);LinearLayout.LayoutParams bodyParams=new LinearLayout.LayoutParams(0,-2,1);bodyParams.leftMargin=dp(14);bodyParams.topMargin=dp(2);row.addView(body,bodyParams);layout.addView(row);
    }
    private TextView text(String value,float size,int color){TextView view=new TextView(this);view.setText(value);view.setTextSize(size);view.setTextColor(color);view.setFontFeatureSettings("kern");return view;}
    private GradientDrawable shape(int fill,int border){GradientDrawable drawable=new GradientDrawable();drawable.setColor(fill);drawable.setCornerRadius(dp(12));if(border!=0)drawable.setStroke(dp(1),border);return drawable;}
    private Button button(String label,int iconId,boolean primary){
        Button button=new Button(this);button.setText(label);button.setAllCaps(false);button.setTextSize(14);button.setTypeface(Typeface.DEFAULT,Typeface.BOLD);button.setTextColor(primary?BACKGROUND:TEXT);button.setPadding(dp(14),0,dp(14),0);button.setMinWidth(0);button.setMinimumWidth(0);
        Drawable icon=getDrawable(iconId).mutate();icon.setTint(primary?BACKGROUND:CHAMPAGNE);icon.setBounds(0,0,dp(18),dp(18));button.setCompoundDrawablesRelative(icon,null,null,null);button.setCompoundDrawablePadding(dp(6));
        StateListDrawable background=new StateListDrawable();background.addState(new int[]{android.R.attr.state_pressed},shape(primary?Color.rgb(210,175,134):Color.rgb(35,44,51),primary?0:CHAMPAGNE));background.addState(new int[]{},shape(primary?CHAMPAGNE:SURFACE,primary?0:BORDER));button.setBackground(new RippleDrawable(android.content.res.ColorStateList.valueOf(primary?0x220B1218:0x22E6C39A),background,shape(Color.WHITE,0)));return button;
    }
    private int dp(float value){return Math.round(value*getResources().getDisplayMetrics().density);}
    private void openSagvero(){
        try{startActivity(new Intent(Intent.ACTION_VIEW,Uri.parse("https://sagvero.com")));}
        catch(ActivityNotFoundException unavailable){Toast.makeText(this,"No browser is available to open sagvero.com.",Toast.LENGTH_SHORT).show();}
    }
    private void startSharing(){
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},1);
        startForegroundService(new Intent(this,SharingService.class));
    }
    @Override protected void onResume(){super.onResume();handler.post(refresh);}
    @Override protected void onPause(){handler.removeCallbacks(refresh);super.onPause();}
}
